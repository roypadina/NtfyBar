import Foundation
import XCTest
@testable import NtfyBarApp
@testable import NtfyBarCore

final class DraftsQATests: QACase {
    @MainActor
    func test_DR01_aReportSentAfterItsWindowWasReopenedDoesNotComeBack() throws {
        // One fixed suite, never one per run: each name leaves a plist behind.
        let suite = "qa.NtfyBarAppTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        FeedbackDraft.defaults = defaults
        defer {
            FeedbackDraft.defaults = .standard
            defaults.removePersistentDomain(forName: suite)
        }
        let app = FeedbackApp(name: "Example", slug: "example", repo: "")
        func openedForm() -> FeedbackFormModel {  // what the window does
            let form = FeedbackFormModel(app: app, kind: .bug)
            form.keepDraft()
            return form
        }
        let first = openedForm()
        first.title = "Made-up title"
        first.details = "Made-up details"
        let reopened = openedForm()  // closed while sending, opened again
        XCTAssertEqual(reopened.details, "Made-up details", "HARNESS: the draft did not come back")
        first.dropSentDraft()
        XCTAssertNil(FeedbackDraft.stored, "HARNESS: the sent draft was not dropped")
        reopened.includeLog.toggle()
        let stored = FeedbackDraft.stored
        evidence("then-stored.txt", "stored after a switch: \(stored.map { "\($0.title) / \($0.details)" } ?? "nothing")\nreopened form: \(reopened.title) / \(reopened.details)")
        knownBug("DR-01", "FeedbackKit.swift dropSentDraft clears the store only; the reopened form writes the sent text again") {
            XCTAssertNil(stored, "the sent report was stored again")
            XCTAssertEqual([reopened.title, reopened.details], ["", ""], "the reopened window still offers the sent text")
        }
    }

    @MainActor
    func test_DR02_aRestoredDraftForASwitchedOffTopicStaysAsItWas() async throws {
        let app = try QAApp(sandbox: sandbox, topics: ["Alpha", "Beta"])
        defer { app.close() }
        let host = "dr02-\(UUID().uuidString.prefix(8).lowercased()).invalid"
        try app.engine.update { $0.servers[0].url = "https://\(host)" }
        app.engine.stop()
        let a = app.topics[0].id, b = app.topics[1].id
        app.model.restoreDrafts()  // as at start; without it a save keeps nothing
        app.model.publishDraft.topicId = a
        app.model.publishDraft.message = "Typed, not sent"
        app.model.saveDrafts()
        try app.engine.update { $0.topics[0].enabled = false }
        app.engine.stop()

        let model = AppModel(engine: try Engine(store: app.store, session: QANetStub.session()))
        model.notifier.sink = { _ in }
        defer { model.engine.stop() }
        model.restoreDrafts()
        let draft = model.publishDraft
        XCTAssertEqual(draft.message, "Typed, not sent", "HARNESS: the draft was not restored")
        draft.selectDefaultTopic(b, enabled: [b])
        draft.send(using: model)
        guard case let .command(command) = CLI.parse(["compose", "--topic", "Beta", "--text", "-"]) else { return XCTFail("HARNESS: parse") }
        let answer = await CommandLineHost(model: model).run(command, input: "other")
        try await Task.sleep(for: .milliseconds(300))
        func posts() -> [String] { QANetStub.requests(host).filter { $0.hasPrefix("POST") || $0.hasPrefix("PUT") } }
        evidence("then-draft.txt", "topic is A: \(draft.topicId == a)\nmessage: \(draft.message)\nsending: \(draft.sending)\nrequests: \(posts())\ncompose: \(answer.exit) \(answer.err)")
        XCTAssertEqual(draft.topicId, a)
        XCTAssertFalse(draft.sending)
        XCTAssertEqual(posts(), [])
        XCTAssertNotEqual(answer.exit, 0)
        XCTAssertTrue(answer.err.contains("Publish already has a draft"), answer.err)
        XCTAssertEqual(draft.message, "Typed, not sent")

        // Positive control: switched on again, the same draft does go out, so the empty list above means something.
        try model.engine.update { $0.topics[0].enabled = true }
        draft.send(using: model)
        let sent = await qaEventually { !posts().isEmpty }
        XCTAssertTrue(sent, "HARNESS: a send never reaches the stub")
        _ = await qaEventually { !draft.sending }
    }
}

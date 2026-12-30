import Foundation
import XCTest
@testable import NtfyBarApp
@testable import NtfyBarCore

final class FilesQAAppTests: QACase {
    @MainActor
    func test_FL06_publishNeverUploadsAFileOfTheDataFolder() async throws {
        let app = try QAApp(sandbox: sandbox, topics: ["Notes"])
        defer { app.close() }
        let host = "fl06-\(UUID().uuidString.prefix(8).lowercased()).invalid"
        try app.engine.update { $0.servers[0].url = "https://\(host)" }
        app.engine.stop()
        let model = AppModel(engine: try Engine(store: app.store, session: QANetStub.session()))
        model.notifier.sink = { _ in }
        defer { model.engine.stop() }
        func uploads() -> [String] { QANetStub.requests(host).filter { $0.hasPrefix("POST") || $0.hasPrefix("PUT") } }

        let fm = FileManager.default
        let config = app.store.configURL
        let symlink = sandbox.appendingPathComponent("symlink.json")
        try fm.createSymbolicLink(at: symlink, withDestinationURL: config)
        let hardlink = sandbox.appendingPathComponent("hardlink.json")
        try fm.linkItem(at: config, to: hardlink)
        let folder = sandbox.appendingPathComponent("folder")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        var log = ""
        for file in [symlink, hardlink, folder] {
            let draft = PublishDraft(title: "Demo", files: [file])
            draft.topicId = app.topics[0].id
            draft.send(using: model)
            let done = await qaEventually { !draft.sending }
            XCTAssert(done, "HARNESS: the send did not end")
            log += "\(file.lastPathComponent): failed \(draft.failed), \(draft.status), uploads \(uploads().count)\n"
            XCTAssertEqual(uploads(), [], file.lastPathComponent)
            XCTAssert(draft.failed, file.lastPathComponent)
            XCTAssert(draft.status.hasPrefix("Couldn't send"), draft.status)
            XCTAssertEqual(draft.files.map(\.url), [file])
        }
        evidence("then-drafts.txt", log)

        // Positive control: an ordinary file does go out.
        let plain = sandbox.appendingPathComponent("plain.txt")
        try Data("qa".utf8).write(to: plain)
        let draft = PublishDraft(title: "Demo", files: [plain])
        draft.topicId = app.topics[0].id
        draft.send(using: model)
        let sent = await qaEventually { !uploads().isEmpty && !draft.sending }
        XCTAssert(sent, "HARNESS: an ordinary file never reaches the stub")
    }
}

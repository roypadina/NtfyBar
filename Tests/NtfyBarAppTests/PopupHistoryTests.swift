import AppKit
import NtfyBarCore
import XCTest
@testable import NtfyBarApp

@MainActor
class HistoryPopupCase: QACase {
    func hidePanels() -> () -> Void {
        _ = NSApplication.shared
        let orderFront = PopupPanel.orderFront, screen = PopupPanel.screenForPopup
        let wait = PopupPanel.snoozes.wait
        PopupPanel.orderFront = { XCTAssertFalse($0.isVisible) }
        return {
            PopupPanel.dismissAll()
            PopupPanel.orderFront = orderFront
            PopupPanel.screenForPopup = screen
            PopupPanel.snoozes.wait = wait
        }
    }

    func makeApp() throws -> QAApp {
        try QAApp(sandbox: sandbox, topics: ["Tests"]) { config in
            config.topics[0].enabled = false
            config.downloadDir = self.sandbox.path
        }
    }

    func steps(_ message: Message, in app: QAApp) -> [NoticeStep] {
        app.engine.history.steps(for: [message])[message.id, default: []]
    }

    func stepWords(_ steps: [NoticeStep]) -> [String] {
        steps.map { [$0.what.rawValue, $0.who.rawValue, $0.code].compactMap { $0 }.joined(separator: "/") }
    }

    func show(_ m: Message, in app: QAApp, style: AlertStyle = .hairline, timeout: Int = 0,
              withoutDismiss: Bool = false) throws -> PopupState {
        var content = PopupContent.forMessage(app.model.request(for: m))
        content.timeoutSec = timeout
        if withoutDismiss { content.buttons.removeAll { $0.action == .dismiss } }
        let performer = app.model.performer
        var prepared: PopupState?
        PopupPanel.show(content, style: style, announce: false, prepare: {
            prepared = $0
            performer.prepareLinks(in: $0)
        }, ifUnread: performer.unreadCheck(for: content), canReplay: performer.replayCheck(for: content),
           perform: performer.handle)
        return try XCTUnwrap(prepared)
    }
}

@MainActor
final class PopupHistoryTests: HistoryPopupCase {
    func testSingleCardActionsRecordTheirOutcomeOnce() async throws {
        let app = try makeApp(), restore = hidePanels()
        defer { restore(); app.close() }
        let performer = app.model.performer
        let file = sandbox.appendingPathComponent("sample.txt")
        try Data("test".utf8).write(to: file)
        let url = URL(string: "https://test.invalid/example")!
        performer.openURL = { _ in true }
        performer.fetchAttachment = { _, _, _ in file }
        let request = NtfyAction(action: "http", label: "Send", url: url.absoluteString)

        let cases: [(String, PopupContent.Button.Action?, String, Bool)] = [
            ("open", .open(url), "acted/you/opened", false),
            ("copy", .copy("text"), "acted/you/copied", true),
            ("download", .attachment(copy: false), "acted/you/file", true),
            ("copy-file", .attachment(copy: true), "acted/you/fileCopied", true),
            ("folder", .attachmentFolder, "acted/you/folder", true),
            ("dismiss", .dismiss, "dismissed/you", false),
            ("cross-without-dismiss", nil, "dismissed/you", false),
            ("http-success", .http(request), "acted/you/button", false),
            ("http-failure", .http(request), "joined/app/buttonFailed", true)
        ]
        for (name, action, expected, showing) in cases {
            var m = app.add(name, store: false)
            m.ntfy.attachment = NtfyAttachment(name: "sample.txt", url: url.absoluteString)
            m.raw = String(decoding: try JSONEncoder().encode(m.ntfy), as: UTF8.self)
            app.engine.history.insert(m)
            let state = try show(m, in: app, withoutDismiss: action == nil)
            performer.performHTTP = { _ in name == "http-success" }
            if let action {
                performer.handle(.init(id: name, label: name, action: action, clears: true), in: state)
            } else {
                PopupView(state: state, perform: performer.handle).card(state).close?.perform()
            }
            let recorded = await qaEventually { self.steps(m, in: app).count >= 2 }
            XCTAssertTrue(recorded, name)
            XCTAssertEqual(stepWords(steps(m, in: app)), ["shown/app/popup", expected], name)
            XCTAssertEqual(PopupPanel.isShowing(topicId: m.topicId, messageId: m.ntfy.id), showing, name)
            PopupPanel.dismissAll()
        }
    }

    func testPreviewGroupingUpdatesReopenAndMenuDismiss() throws {
        let app = try makeApp(), restore = hidePanels()
        defer { restore(); app.close() }
        var previewSteps = 0
        let original = PopupPanel.onStep
        PopupPanel.onStep = { content, step in
            if content.key == "preview" { previewSteps += 1 }
            original(content, step)
        }
        defer { PopupPanel.onStep = original }
        PopupPanel.showPreview(.normal, styles: [:])
        XCTAssertTrue(PopupPanel.isPreviewShowing)
        let first = app.add("first"), second = app.add("second")
        let a = try show(first, in: app)
        let b = try show(second, in: app)
        let c = try show(first, in: app)
        XCTAssertTrue(a === c)
        XCTAssertFalse(PopupPanel.isPreviewShowing)
        let feed = PopupFeed([a, b])
        feed.toggle(a.content.key)
        feed.toggle(a.content.key)
        a.expanded.toggle()
        a.expanded.toggle()
        XCTAssertEqual(stepWords(steps(first, in: app)), ["shown/app/popup"])
        XCTAssertEqual(stepWords(steps(second, in: app)), ["shown/app/popup"])
        app.model.showRecent(first)
        let dismiss = try XCTUnwrap(StatusItem.makeMenu(app.model).item(withTitle: "Dismiss All Popups"))
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(dismiss.action), to: dismiss.target, from: dismiss))
        XCTAssertEqual(PopupPanel.count, 0)
        XCTAssertEqual(stepWords(steps(first, in: app)), ["shown/app/popup", "shownAgain/you", "dismissed/you"])
        XCTAssertEqual(stepWords(steps(second, in: app)), ["shown/app/popup", "dismissed/you"])
        XCTAssertEqual(previewSteps, 0)
    }

    func testTimeoutOfSingleCardAndEveryMessageInAThread() async throws {
        let app = try makeApp(), restore = hidePanels()
        defer { restore(); app.close() }
        for style in [AlertStyle.hairline, .thread] {
            let messages = (0..<(style == .thread ? 2 : 1)).map { app.add("\(style)-\($0)") }
            for m in messages { _ = try show(m, in: app, style: style, timeout: 1) }
            let closed = await qaEventually { PopupPanel.count == 0 }
            XCTAssertTrue(closed)
            for m in messages { XCTAssertEqual(stepWords(steps(m, in: app)), ["shown/app/popup", "timedOut/app"]) }
        }
    }

    func testListSnoozeRechecksEligibilityAndReplacesItsTimer() async throws {
        let app = try makeApp(), restore = hidePanels()
        defer { restore(); app.close() }
        var waits: [Int: CheckedContinuation<Void, Never>] = [:]
        PopupPanel.snoozes.wait = { seconds in await withCheckedContinuation { waits[seconds] = $0 } }
        defer { for wait in waits.values { wait.resume() } }

        let performer = app.model.performer
        let read = app.add("read", read: true)
        let row = app.list().state(read)
        XCTAssertNotNil(row.snooze)
        row.snooze?(60)
        XCTAssertEqual(app.history["read"], false)
        let recordedUntil = try XCTUnwrap(steps(read, in: app).last?.until)
        let scheduledUntil = try XCTUnwrap(PopupPanel.snoozedUntil(topicId: read.topicId, messageId: read.ntfy.id))
        XCTAssertEqual(recordedUntil.timeIntervalSince1970, scheduledUntil.timeIntervalSince1970, accuracy: 0.001)
        let firstWait = await qaEventually { waits[60] != nil }
        XCTAssertTrue(firstWait)
        performer.snooze(read, seconds: 120)
        let secondWait = await qaEventually { waits[120] != nil }
        XCTAssertTrue(secondWait)
        waits.removeValue(forKey: 60)?.resume()
        XCTAssertFalse(PopupPanel.isShowing(topicId: read.topicId, messageId: read.ntfy.id))
        waits.removeValue(forKey: 120)?.resume()
        let woke = await qaEventually { PopupPanel.isShowing(topicId: read.topicId, messageId: read.ntfy.id) }
        XCTAssertTrue(woke)
        XCTAssertEqual(stepWords(steps(read, in: app)), ["snoozed/you", "snoozed/you", "shownAgain/app"])

        performer.snooze(read, seconds: 180)
        XCTAssertFalse(PopupPanel.isShowing(topicId: read.topicId, messageId: read.ntfy.id))
        let whileUp = await qaEventually { waits[180] != nil }
        XCTAssertTrue(whileUp)
        app.model.showRecent(read)
        waits.removeValue(forKey: 180)?.resume()
        XCTAssertNil(PopupPanel.snoozedUntil(topicId: read.topicId, messageId: read.ntfy.id))
        XCTAssertEqual(stepWords(steps(read, in: app)).suffix(2), ["snoozed/you", "shownAgain/you"])

        var sent = app.add("sent", read: true, store: false)
        sent.sent = true
        app.engine.history.insert(sent)
        XCTAssertNil(app.list().state(sent).snooze)
        performer.snooze(sent, seconds: 190)
        XCTAssertEqual(app.history["sent"], true)
        XCTAssertTrue(steps(sent, in: app).isEmpty)

        for (name, expected) in [("muted", "notShown/app/muted"), ("paused", "notShown/app/paused"),
                                 ("deleted", nil), ("read-meanwhile", nil)] {
            let message = app.add(name)
            performer.snooze(message, seconds: 200)
            let scheduled = await qaEventually { waits[200] != nil }
            XCTAssertTrue(scheduled)
            switch name {
            case "muted": try app.engine.update { $0.topics[0].mutedUntil = .distantFuture }
            case "paused": try app.engine.update { $0.pausedUntil = .distantFuture }
            case "deleted": app.engine.delete(message)
            default: app.engine.markRead(message)
            }
            waits.removeValue(forKey: 200)?.resume()
            let ended = await qaEventually { PopupPanel.snoozedUntil(topicId: message.topicId, messageId: message.ntfy.id) == nil }
            XCTAssertTrue(ended)
            XCTAssertFalse(PopupPanel.isShowing(topicId: message.topicId, messageId: message.ntfy.id))
            let expectedSteps = name == "deleted" ? [] : ["snoozed/you"] + [expected].compactMap { $0 }
            XCTAssertEqual(stepWords(steps(message, in: app)), expectedSteps)
            try app.engine.update { $0.topics[0].mutedUntil = nil; $0.pausedUntil = nil }
        }
    }

    func testCardSnoozeUsesTheSameSchedulerAsTheList() async throws {
        let app = try makeApp(), restore = hidePanels()
        defer { restore(); app.close() }
        var timer: CheckedContinuation<Void, Never>?
        PopupPanel.snoozes.wait = { _ in await withCheckedContinuation { timer = $0 } }
        defer { timer?.resume() }
        let m = app.add("card-snooze")
        let state = try show(m, in: app)
        let snooze = try XCTUnwrap(state.snooze)
        snooze(900)
        XCTAssertFalse(PopupPanel.isShowing(topicId: m.topicId, messageId: m.ntfy.id))
        XCTAssertNotNil(PopupPanel.snoozedUntil(topicId: m.topicId, messageId: m.ntfy.id))
        let scheduled = await qaEventually { timer != nil }
        XCTAssertTrue(scheduled)
        let waiting = timer
        timer = nil
        waiting?.resume()
        let returned = await qaEventually { PopupPanel.isShowing(topicId: m.topicId, messageId: m.ntfy.id) }
        XCTAssertTrue(returned)
        XCTAssertEqual(stepWords(steps(m, in: app)), ["shown/app/popup", "snoozed/you", "shownAgain/app"])
    }

    /// A rule can show a plugin's card beside the message's own: each keeps its own snooze, as before the history.
    func testTwoCardsOfOneMessageBothComeBack() async throws {
        let snoozes = PopupSnoozes()
        var waits: [Int: CheckedContinuation<Void, Never>] = [:]
        snoozes.wait = { seconds in await withCheckedContinuation { waits[seconds] = $0 } }
        var shown: [String] = []
        snoozes.snooze("m", message: "m", seconds: 1, ifEligible: { true }) { shown.append("own") }
        snoozes.snooze("plugin/m", message: "m", seconds: 2, ifEligible: { true }) { shown.append("plugin") }
        let scheduled = await qaEventually { waits.count == 2 }
        XCTAssertTrue(scheduled)
        for wait in waits.values { wait.resume() }
        let back = await qaEventually { shown.count == 2 }
        XCTAssertTrue(back)
        XCTAssertNil(snoozes.until(message: "m"))
    }

    func testNoScreenRetryRecordsOnlyWhenItWasHeldBack() async throws {
        let app = try makeApp(), restore = hidePanels()
        defer { restore(); app.close() }
        let screen = PopupPanel.screenForPopup
        PopupPanel.screenForPopup = { nil }
        var timer: CheckedContinuation<Void, Never>?
        PopupPanel.snoozes.wait = { _ in await withCheckedContinuation { timer = $0 } }
        defer { timer?.resume() }
        let message = app.add("no-screen")
        _ = try show(message, in: app)
        XCTAssertTrue(steps(message, in: app).isEmpty)
        let scheduled = await qaEventually { timer != nil }
        XCTAssertTrue(scheduled)
        try app.engine.update { $0.pausedUntil = .distantFuture }
        PopupPanel.screenForPopup = screen
        let waiting = timer
        timer = nil
        waiting?.resume()
        let logged = await qaEventually { !self.steps(message, in: app).isEmpty }
        XCTAssertTrue(logged)
        XCTAssertEqual(stepWords(steps(message, in: app)), ["notShown/app/paused"])
        XCTAssertEqual(PopupPanel.count, 0)
    }

    func testListNeverSendsTheWebRequestAndRecordsActualReadChanges() async throws {
        let app = try makeApp(), restore = hidePanels()
        defer { restore(); app.close() }
        var message = app.add("sender", store: false)
        let http = NtfyAction(action: "http", label: "Send", url: "https://test.invalid/send")
        message.ntfy.actions = [http, http, NtfyAction(action: "view", label: "View", url: "https://test.invalid/view")]
        message.raw = String(decoding: try JSONEncoder().encode(message.ntfy), as: UTF8.self)
        app.engine.history.insert(message)
        let list = app.list(), state = list.state(message), performer = app.model.performer
        var requests = 0
        performer.performHTTP = { _ in requests += 1; return true }
        let original = PopupContent.forMessage(app.model.request(for: message))
        XCTAssertEqual(state.content.buttons.filter { $0.action == .showPopup }.count, 1)
        XCTAssertTrue(state.content.buttons.contains { if case .open = $0.action { true } else { false } })
        XCTAssertFalse(state.content.buttons.contains { if case .http = $0.action { true } else { false } })

        list.toggle(message)
        list.toggle(message)
        app.model.setRead(message, true)
        app.model.setRead(message, false)
        app.model.setRead(message, false)
        XCTAssertEqual(stepWords(steps(message, in: app)), ["acted/you/read", "acted/you/unread"])
        _ = try show(message, in: app)
        list.refreshActions()
        // Also not while its pop-up is open.
        XCTAssertFalse(state.content.buttons.contains { if case .http = $0.action { true } else { false } })
        let send = try XCTUnwrap(original.buttons.first { if case .http = $0.action { true } else { false } })
        performer.handle(send, in: state)
        await Task.yield()
        XCTAssertEqual(requests, 0)
        PopupPanel.dismissAll()
        performer.handle(try XCTUnwrap(state.content.buttons.first { $0.action == .showPopup }), in: state)
        XCTAssertTrue(PopupPanel.isShowing(topicId: message.topicId, messageId: message.ntfy.id))
        performer.handle(send, in: PopupState(original, style: .hairline))
        let sent = await qaEventually { requests == 1 && self.steps(message, in: app).last?.code == "button" }
        XCTAssertTrue(sent)
        XCTAssertEqual(stepWords(steps(message, in: app)),
                       ["acted/you/read", "acted/you/unread", "shown/app/popup", "shownAgain/you", "acted/you/button"])
        performer.handle(.init(id: "dismiss", label: "Dismiss", action: .dismiss), in: state)
        XCTAssertEqual(steps(message, in: app).last?.code, "button")
    }
}

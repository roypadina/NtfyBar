import AppKit
import NtfyBarCore
import SQLite3
import UserNotifications
import XCTest
@testable import NtfyBarApp

@MainActor
final class AppNoticeHistoryTests: HistoryPopupCase {
    private func entries(_ app: QAApp) -> [NoticeEntry] { app.engine.ownNotices.loadNow().entries }

    private func click(_ request: UNNotificationRequest, action: String = UNNotificationDefaultActionIdentifier, in app: QAApp) {
        let content = request.content, info = content.userInfo
        app.model.notifier.handle(action: action, category: content.categoryIdentifier,
                                  topicId: (info["topicId"] as? String).flatMap(UUID.init(uuidString:)), id: info["id"] as? String,
                                  output: info["output"] as? Bool ?? false, path: info["path"] as? String,
                                  notice: (info["notice"] as? String).flatMap(UUID.init(uuidString:)))
    }

    private func store(_ message: Message, in app: QAApp, configure: (inout NtfyMessage) -> Void) throws -> Message {
        var message = message
        configure(&message.ntfy)
        message.raw = String(decoding: try JSONEncoder().encode(message.ntfy), as: UTF8.self)
        XCTAssertEqual(app.engine.history.insert(message), .inserted)
        return message
    }

    func testBannerAndPopupOfOneMessageAndBannerActions() throws {
        let app = try makeApp(), restore = hidePanels()
        defer { restore(); app.close() }
        var posted: [UNNotificationRequest] = []
        app.model.notifier.requestSink = { request, _, _ in posted.append(request) }
        let m = try store(app.add("message", store: false), in: app) { $0.click = "https://test.invalid" }
        app.model.performer.openURL = { _ in true }
        var request = app.model.request(for: m)
        request.settings.timeoutSec = 0
        app.model.performer.perform([.notify(m, label: "Tests"), .popup(request)])
        let banner = try XCTUnwrap(posted.first)
        click(banner, action: "copy", in: app)
        click(banner, action: "open", in: app)
        click(banner, in: app)
        XCTAssertEqual(stepWords(steps(m, in: app)),
                       ["shown/app/banner", "shown/app/popup", "acted/you/copied", "acted/you/opened", "acted/you/opened"])
        XCTAssertTrue(entries(app).isEmpty)
    }

    func testOwnNoticesStaySeparateAndCarryTheirIDs() async throws {
        let app = try makeApp(), restore = hidePanels()
        defer { restore(); app.close() }
        var posted: [UNNotificationRequest] = []
        app.model.notifier.requestSink = { request, _, _ in posted.append(request) }
        let performer = app.model.performer, topic = app.topics[0].id
        var openedHistory = 0, openedSettings = 0
        performer.showHistory = { openedHistory += 1 }
        performer.openURL = { _ in true }
        app.model.notifier.showServerSettings = { openedSettings += 1 }
        performer.perform([.summaryNotification(topicId: topic, label: "Tests", count: 5)])
        let away = try XCTUnwrap(entries(app).first { $0.kind == "away" })
        XCTAssertEqual(away.title, "5 messages while away")
        XCTAssertEqual(away.place, "Tests")
        XCTAssertEqual(away.refs, ["topic": topic.uuidString, "count": "5"])
        XCTAssertEqual(stepWords(away.steps), ["shown/app/banner"])
        XCTAssertEqual(posted.last?.content.userInfo["notice"] as? String, away.id.uuidString)
        click(try XCTUnwrap(posted.last), in: app)
        XCTAssertEqual(stepWords(try XCTUnwrap(entries(app).first { $0.id == away.id }).steps), ["shown/app/banner", "acted/you/opened"])

        performer.perform([.floodNotification(topicId: topic, label: "Tests"), .summaryPopup(topicId: topic, label: "Tests", count: 1)])
        let floodBanner = try XCTUnwrap(posted.last)
        let flood = try XCTUnwrap(entries(app).first { $0.kind == "flood" })
        XCTAssertEqual(flood.title, "Many messages at once")
        XCTAssertEqual(floodBanner.content.userInfo["notice"] as? String, flood.id.uuidString)
        performer.showSummaryPopup(topicId: topic, label: "Tests", count: 2)
        PopupPanel.dismissAll(step: NoticeStep(what: .dismissed, who: .you))
        performer.showSummaryPopup(topicId: topic, label: "Tests", count: 3)
        click(floodBanner, in: app)
        XCTAssertEqual(openedHistory, 2)
        let latest = try XCTUnwrap(entries(app).first { $0.id == flood.id })
        XCTAssertEqual(stepWords(latest.steps), ["shown/app/banner", "shown/app/popup", "dismissed/you", "shownAgain/app", "acted/you/opened"])
        XCTAssertEqual(entries(app).filter { $0.kind == "flood" }.count, 1)

        app.model.postServerRefusal(NotificationText(title: "Server banner details", body: "An error with an address"))
        let serverBanner = try XCTUnwrap(posted.last)
        click(serverBanner, in: app)
        XCTAssertEqual(openedSettings, 1)
        let server = try XCTUnwrap(entries(app).first { $0.kind == "server" })
        XCTAssertEqual(server.title, "NtfyBar can't receive")
        XCTAssertTrue(server.refs.isEmpty)
        XCTAssertEqual(stepWords(server.steps), ["shown/app/banner", "acted/you/opened"])
        XCTAssertEqual(serverBanner.content.userInfo["notice"] as? String, server.id.uuidString)

        app.model.postHistoryNotices(migration: ["absorbed rule sample"], newHistory: NotificationText(title: "History banner", body: "Old path"))
        let history = entries(app).filter { $0.kind == "history" }
        XCTAssertEqual(Set(history.map(\.title)), ["NtfyBar 1.4 moved rules into topic plans", "NtfyBar started a new message history"])
        XCTAssertEqual(Set(posted.suffix(2).compactMap { $0.content.userInfo["notice"] as? String }), Set(history.map { $0.id.uuidString }))
        XCTAssertTrue(history.allSatisfy { stepWords($0.steps) == ["shown/app/banner"] })

        app.model.recordUpdateNotice("1.20.0", event: .shown)
        app.model.recordUpdateNotice("1.20.0", event: .later(until: Date().addingTimeInterval(3600)))
        app.model.recordUpdateNotice("1.20.0", event: .shown)
        app.model.recordUpdateNotice("1.20.0", event: .closed)
        app.model.recordUpdateNotice("1.20.0", event: .openedWhatsNew)
        let update = try XCTUnwrap(entries(app).first { $0.kind == "update" })
        XCTAssertEqual(update.id, NoticeHistory.id(from: "update@1.20.0"))
        XCTAssertEqual(update.title, "NtfyBar 1.20.0 is ready")
        XCTAssertTrue(update.refs.isEmpty)
        XCTAssertEqual(stepWords(update.steps),
                       ["shown/app/updateShown", "snoozed/you/updateLater", "shownAgain/app/updateShown",
                        "closed/you/updateClosed", "acted/you/updateOpened"])
        XCTAssertNotNil(update.steps[1].until)

        let file = sandbox.appendingPathComponent("test.txt")
        try Data("test".utf8).write(to: file)
        performer.fetchAttachment = { _, _, _ in file }
        let start = posted.count
        for n in 1...3 {
            let m = try store(app.add("file-\(n)", store: false), in: app) {
                $0.attachment = NtfyAttachment(name: "test.txt", url: "https://test.invalid/test.txt")
            }
            performer.perform([.notify(m, label: "Tests"), .attachment(m, copyAfterSec: n == 2 ? 0 : nil)])
            let arrived = await qaEventually { posted.count == start + n }
            XCTAssertTrue(arrived)
            if n == 1 {
                let firstFile = try XCTUnwrap(posted.last)
                click(firstFile, action: "open", in: app)
                click(firstFile, action: "open-folder", in: app)
                XCTAssertEqual(stepWords(steps(m, in: app)), ["joined/app/saved", "shown/app/banner", "acted/you/file", "acted/you/folder"])
            } else {
                XCTAssertEqual(stepWords(steps(m, in: app)), [n == 2 ? "joined/app/savedCopied" : "joined/app/saved"])
            }
        }
        let fileBanner = try XCTUnwrap(posted.last)
        click(fileBanner, action: "open-folder", in: app)
        let files = try XCTUnwrap(entries(app).first { $0.kind == "files" })
        XCTAssertEqual(files.title, "Files saved")
        XCTAssertEqual(files.refs, ["topic": topic.uuidString, "message": "file-2", "count": "2", "folder": EffectPerformer.folderRef(sandbox)])
        XCTAssertEqual(stepWords(files.steps), ["shown/app/banner", "joined/app/saved", "acted/you/folder"])
        XCTAssertEqual(posted.dropLast().last?.content.userInfo["notice"] as? String, files.id.uuidString)
        XCTAssertEqual(fileBanner.content.userInfo["notice"] as? String, files.id.uuidString)

        let prior = entries(app)
        app.model.notifier.post(NotificationText(title: "Copied", body: ""), category: nil)
        XCTAssertEqual(entries(app), prior)
        XCTAssertNil(posted.last?.content.userInfo["notice"])
        XCTAssertTrue(app.engine.clearHistory(topicId: topic))
        performer.showSummaryPopup(topicId: topic, label: "Tests", count: 4)
        click(floodBanner, in: app)
        XCTAssertFalse(entries(app).contains { $0.kind == "flood" })
    }

    func testANewFloodBurstGetsItsOwnEntryEvenWithAnOldCardOnScreen() throws {
        let app = try QAApp(sandbox: sandbox, topics: ["Tests"]) {
            $0.topics[0].alerts["3"] = AlertBand(show: .both, timeoutSec: 0)
        }
        let restore = hidePanels()
        defer { restore(); app.close() }
        let performer = app.model.performer, dispatcher = app.engine.dispatcher
        let start = Date()
        for (burst, gap) in [("first", 0.0), ("second", 60.0)] {
            for i in 0..<7 {
                let message = app.add("\(burst)-\(i)")
                let effects = dispatcher.handle(message, config: app.engine.config, now: start.addingTimeInterval(gap + Double(i)))
                performer.perform(effects.filter {
                    switch $0 {
                    case .summaryPopup, .floodNotification: true
                    default: false
                    }
                })
            }
        }
        let floods = entries(app).filter { $0.kind == "flood" }
        XCTAssertEqual(floods.count, 2)
        XCTAssertEqual(Set(floods.map { stepWords($0.steps) }), [["shown/app/banner", "shown/app/popup"]])  // the open card now tells about the second one
        XCTAssertEqual(PopupPanel.count, 1)
        PopupPanel.dismissAll(step: NoticeStep(what: .dismissed, who: .you))
        let current = try XCTUnwrap(entries(app).first { $0.steps.last?.what == .dismissed })
        performer.showSummaryPopup(topicId: app.topics[0].id, label: "Tests", count: 3)
        let reopened = try XCTUnwrap(entries(app).first { $0.id == current.id })
        XCTAssertEqual(stepWords(reopened.steps), ["shown/app/banner", "shown/app/popup", "dismissed/you", "shownAgain/app"])
    }

    func testAppHistoryLeavesTextAndAddressesOutOfBothStores() async throws {
        let marker = "zqxhistorymarker", host = "\(marker).invalid"
        let url = URL(string: "https://\(host)/\(marker)")!
        let command = CommandSettings(command: "printf %s \(marker)", timeoutSec: 2)
        let shellSettings = ProcessInfo.processInfo.environment["ZDOTDIR"]
        setenv("ZDOTDIR", sandbox.path, 1)
        defer { if let shellSettings { setenv("ZDOTDIR", shellSettings, 1) } else { unsetenv("ZDOTDIR") } }
        QAStubHTTP.register(host) { _ in (401, "{}") }
        let app = try QAApp(sandbox: sandbox, topics: ["Tests"], session: QAStubHTTP.session()) {
            $0.servers[0].url = "https://\(host)"
            $0.topics[0].command = command
            $0.downloadDir = self.sandbox.path
        }
        let restore = hidePanels()
        defer { restore(); app.close() }
        let file = sandbox.appendingPathComponent("\(marker).txt")
        try Data("test".utf8).write(to: file)
        let m = try store(app.add("private-fields", store: false), in: app) { message in
            message.title = marker
            message.message = "\(marker) \(url.absoluteString)"
            message.click = url.absoluteString
            message.attachment = NtfyAttachment(name: marker, url: url.absoluteString)
            message.actions = [NtfyAction(action: "view", label: marker, url: url.absoluteString)]
        }
        let performer = app.model.performer
        performer.openURL = { _ in true }
        performer.fetchAttachment = { _, _, _ in file }
        let state = try show(m, in: app)
        PopupView.openLink(url, in: state)
        let attachment = try XCTUnwrap(state.content.attachment?.url)
        PopupView.openLink(attachment, in: state)
        let sender = try XCTUnwrap(state.content.buttons.first { $0.senderHost != nil })
        performer.handle(sender, in: state)
        performer.perform([.notify(m, label: "Tests"), .attachment(m, copyAfterSec: nil)])
        let saved = await qaEventually { self.steps(m, in: app).contains { $0.code == "saved" } }
        XCTAssertTrue(saved)
        performer.perform([.runCommand(command, m, label: "Tests", output: CommandOutput(title: "{output}", body: "{output}"))])
        let output = await qaEventually { self.steps(m, in: app).contains { $0.code == "output" } }
        XCTAssertTrue(output)
        XCTAssertTrue(app.posted.contains { $0.title == marker && $0.body == marker })

        app.engine.start()
        let refused = await qaEventually { self.entries(app).contains { $0.kind == "server" } }
        XCTAssertTrue(refused)
        app.model.postHistoryNotices(migration: [], newHistory: NotificationText(title: marker, body: file.path))
        XCTAssertEqual(entries(app).count, 2)
        let notices = try String(contentsOf: app.store.directory.appendingPathComponent("notices.jsonl"), encoding: .utf8)
        XCTAssertFalse(notices.contains(marker))
        let all = stepWords(steps(m, in: app))
        XCTAssertEqual(all.filter { $0 == "acted/you/link" }.count, 2)
        XCTAssertTrue(all.contains("acted/you/opened"))
        XCTAssertTrue(all.contains("joined/rule/output"))

        var database: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(database) }
        XCTAssertEqual(sqlite3_open_v2(app.store.historyURL.path, &database, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
        let sql = "SELECT COUNT(*) FROM steps WHERE (topic_id || id || at || what || who || coalesce(code, '') || coalesce(name, '') || coalesce(until, '')) LIKE ?"
        XCTAssertEqual(sqlite3_prepare_v2(database, sql, -1, &statement, nil), SQLITE_OK)
        let pattern = "%\(marker)%"
        pattern.withCString { value in
            XCTAssertEqual(sqlite3_bind_text(statement, 1, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)), SQLITE_OK)
        }
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        XCTAssertEqual(sqlite3_column_int(statement, 0), 0)
    }

    func testFailedDownloadAndQuitFallbackStillRecordBanner() async throws {
        let app = try makeApp()
        defer { app.close() }
        var posted: [UNNotificationRequest] = []
        app.model.notifier.requestSink = { request, _, _ in posted.append(request) }
        let performer = app.model.performer
        func addFile(_ id: String) throws -> Message {
            try store(app.add(id, store: false), in: app) {
                $0.attachment = NtfyAttachment(name: "test.txt", url: "https://test.invalid/test.txt")
            }
        }
        let failed = try addFile("failure")
        performer.fetchAttachment = { _, _, _ in throw CocoaError(.fileReadUnknown) }
        performer.perform([.notify(failed, label: "Tests"), .attachment(failed, copyAfterSec: nil)])
        let postedFailure = await qaEventually { posted.count == 1 }
        XCTAssertTrue(postedFailure)
        XCTAssertEqual(stepWords(steps(failed, in: app)), ["joined/app/fileFailed", "shown/app/banner"])

        let pending = try addFile("pending")
        performer.perform([.notify(pending, label: "Tests"), .attachment(pending, copyAfterSec: nil)])
        performer.flushFileNotices()
        performer.flushFileNotices()
        XCTAssertEqual(stepWords(steps(pending, in: app)), ["shown/app/banner"])
        XCTAssertEqual(posted.count, 2)
        let finished = await qaEventually { self.steps(pending, in: app).count == 2 }
        XCTAssertTrue(finished)
        XCTAssertEqual(stepWords(steps(pending, in: app)), ["shown/app/banner", "joined/app/fileFailed"])
        XCTAssertEqual(posted.count, 2)
    }
}

import Foundation
import NtfyBarCore
import XCTest
@testable import NtfyBarApp

final class HistoryListTests: QACase {
    private func notice(at: Date, topic: UUID? = nil, kind: String = "files", text: String? = nil) -> NoticeEntry {
        let refs = topic.map { ["topic": $0.uuidString] } ?? [:]
        return NoticeEntry(kind: kind, title: "", text: text, refs: refs,
                           steps: [NoticeStep(at: at, what: .shown, who: .app, code: "banner")])
    }

    @MainActor
    func testNoticeWaitsForTheOlderPageAndUsesLastShownTime() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        let first = app.add("first")
        app.add("gap", store: false)
        let second = app.add("second")
        for i in 0..<49 { app.add("new-\(i)") }
        var between = notice(at: first.date.addingTimeInterval(-60))
        between.steps.append(NoticeStep(at: first.date.addingTimeInterval(1), what: .shownAgain, who: .app))
        between.steps.append(NoticeStep(at: second.date.addingTimeInterval(300), what: .acted, who: .you, code: "folder"))
        app.engine.ownNotices.beginNow(between)
        runMainLoop(2, until: { app.model.notices.entries.count == 1 })
        let list = app.list()
        XCTAssertTrue(list.hasMore)
        XCTAssertFalse(list.items.contains(.notice(between)))
        XCTAssertEqual(list.items.last?.id, second.id)
        list.loadMore()
        XCTAssertEqual(list.items.suffix(3).map(\.id), [second.id, between.id.uuidString, first.id])
        XCTAssertEqual(list.unread, 51)
        XCTAssertFalse(list.hasMore)
    }

    @MainActor
    func testNoticeFiltersSearchAndRemovedTopics() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        let shown = app.topics[0].id, hidden = app.topics[1].id
        try app.engine.update { $0.topics[1].inPanel = false }
        let a = notice(at: Date(), topic: shown, text: "Report in Downloads")
        let b = notice(at: Date(), topic: hidden, kind: "flood")
        let c = notice(at: Date(), kind: "server")
        for item in [a, b, c] { app.engine.ownNotices.beginNow(item) }
        runMainLoop(2, until: { app.model.notices.entries.count == 3 })
        for list in [app.list(), RecentList(history: app.model)] {
            // Left out of the panel, as its messages are; History shows everything.
            let leftOut: [NoticeEntry] = list.inPanel ? [] : [b]
            XCTAssertEqual(Set(list.items.map(\.id)), Set(([a, c] + leftOut).map(\.id.uuidString)))
            list.filter = HistoryFilter(topicId: shown)
            XCTAssertEqual(list.items, [.notice(a)])
            list.filter = HistoryFilter(topicId: hidden)
            XCTAssertEqual(list.items, leftOut.map(HistoryItem.notice))
            list.filter = HistoryFilter(unreadOnly: true)
            XCTAssertTrue(list.items.isEmpty)
            for query in ["2 FILES SAVED", "downloads", "Builds", "Sent to Notification Center"] {
                list.filter = HistoryFilter(topicId: shown, text: query)
                XCTAssertEqual(list.items, [.notice(a)], query)
            }
            list.filter = HistoryFilter(text: "unknown")
            XCTAssertTrue(list.items.isEmpty)
        }
        try app.engine.removeTopic(shown)
        runMainLoop(2, until: { app.model.notices.entries.count == 2 })
        XCTAssertEqual(app.list().items, [.notice(c)])
        XCTAssertFalse(app.engine.ownNotices.loadNow().entries.contains { $0.id == a.id })
        // If a late notice arrives for the old topic, it still has no place in either list.
        app.engine.ownNotices.beginNow(a)
        runMainLoop(2, until: { app.model.notices.entries.count == 3 })
        XCTAssertEqual(app.list().items, [.notice(c)])
        XCTAssertEqual(Set(RecentList(history: app.model).items.map(\.id)), Set([b.id.uuidString, c.id.uuidString]))
    }

    @MainActor
    func testKeysOpenDeleteAndUndoAcrossBothKinds() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        let older = app.add("older")
        app.add("gap", store: false)
        let newer = app.add("newer")
        let note = notice(at: older.date.addingTimeInterval(1))
        app.engine.ownNotices.beginNow(note)
        runMainLoop(2, until: { app.model.notices.entries.count == 1 })
        let list = app.list()
        let host = QAHost(panel: list)
        defer { host.close() }
        host.press(.down)
        XCTAssertEqual(list.cursor, newer.id)
        host.press(.space)
        XCTAssertEqual(list.open, newer.id)
        XCTAssertTrue(app.history[newer.ntfy.id] == true)
        XCTAssertEqual(list.steps[newer.id]?.last?.code, "read")
        host.press(.down)
        XCTAssertEqual(list.cursor, note.id.uuidString)
        host.press(.enter)
        XCTAssertEqual(list.open, note.id.uuidString)
        host.press(.c)
        host.press(.r)
        XCTAssertEqual(list.open, note.id.uuidString)
        XCTAssertNil(app.pasteboard.string(forType: .string))
        XCTAssertFalse(app.history[older.ntfy.id] == true)
        host.press(.backspace)
        XCTAssertNil(list.open)
        XCTAssertEqual(list.cursor, older.id)
        XCTAssertFalse(list.items.contains(.notice(note)))
        app.model.undo.undo()
        runMainLoop(2, until: { list.items.contains(.notice(note)) })
        XCTAssertTrue(list.items.contains(.notice(note)))
        host.press(.forwardDelete)
        XCTAssertNil(app.history[older.ntfy.id])
        app.model.undo.undo()
        XCTAssertEqual(app.history[older.ntfy.id], false)
    }

    @MainActor
    func testHistoryWindowKeysUseSameSingleOpenRow() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        let older = app.add("older")
        let note = notice(at: older.date.addingTimeInterval(30))
        app.engine.ownNotices.beginNow(note)
        runMainLoop(2, until: { app.model.notices.entries.count == 1 })
        let list = RecentList(history: app.model)
        let host = QAHost(HistoryView(list: list), size: CGSize(width: 640, height: 480))
        defer { host.close() }
        // The window opens with the search field ready to type in; ↓ goes on to the list.
        func field(_ view: NSView) -> NSTextField? { (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(field).first }
        XCTAssertTrue(host.window.makeFirstResponder(try XCTUnwrap(field(host.window.contentView!))))
        host.wait()
        host.press(.down)
        host.press(.space)
        XCTAssertEqual(list.open, note.id.uuidString)
        host.press(.down)
        host.press(.enter)
        XCTAssertEqual(list.open, older.id)
        XCTAssertTrue(app.history[older.ntfy.id] == true)
        host.press(.up)
        host.press(.enter)
        XCTAssertEqual(list.open, note.id.uuidString)
    }

    @MainActor
    func testStatusLineSymbolsAndVoiceOver() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        let message = app.add("one")
        func step(_ what: NoticeStep.What, who: NoticeStep.Who = .app, code: String? = nil) -> NoticeStep {
            NoticeStep(what: what, who: who, code: code)
        }
        let outcomes: [(NoticeStep, String, String, Bool)] = [
            (step(.timedOut), "Missed: closed by itself", "clock.fill", false),
            (step(.notShown, code: "muted"), "Not shown: topic muted", "bell.slash", false),
            (step(.runFailed, who: .rule, code: "command"), "Its command failed", "gearshape.2.fill", true),
            (step(.acted, who: .you, code: "opened"), "You opened it", "person.fill", false)
        ]
        for (step, text, symbol, failed) in outcomes {
            let line = HistoryStatusLine.message(steps: [step], read: false, backAt: nil, showing: false)
            XCTAssertEqual(line, HistoryStatusLine(text: text, symbol: symbol, failed: failed))
            let row = HistoryRow(message: message, label: "Builds", status: line)
            XCTAssertTrue(row.spoken.hasSuffix(text))
        }
        let back = Date().addingTimeInterval(900)
        XCTAssertEqual(HistoryStatusLine.message(steps: [], read: false, backAt: back, showing: false)?.symbol, "moon.zzz")
        XCTAssertNil(HistoryStatusLine.message(steps: [], read: true, backAt: back, showing: false))
        XCTAssertNil(HistoryStatusLine.message(steps: [step(.timedOut)], read: false, backAt: nil, showing: true))
        XCTAssertNil(HistoryStatusLine.message(steps: [step(.shown)], read: false, backAt: nil, showing: false))
    }

    @MainActor
    func testRetentionDigitsLimitsAndPurgeWarning() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        XCTAssertEqual(TopicHistoryRetention.digits("12x3!-"), "123")
        for (text, expected) in [("0", 1), ("0097", 97), ("1", 1), ("365", 365), ("366", 365), (String(repeating: "9", count: 25), 365)] {
            XCTAssertEqual(TopicHistoryRetention.days(text), expected)
        }
        XCTAssertNil(TopicHistoryRetention.days(""))
        let topic = app.topics[0]
        for i in 1...12 { app.add("old-\(i)") }
        func warning(_ draft: Retention) -> String? {
            TopicHistoryRetention.warning(saved: topic.retention, draft: draft) {
                app.engine.history.purgeCount(topicId: topic.id, keep: draft.count, days: draft.days)
            }
        }
        XCTAssertEqual(warning(Retention(days: 1)), "Saving deletes 12 messages from this Mac.")
        XCTAssertEqual(warning(Retention(count: 11)), "Saving deletes 1 message from this Mac.")
        XCTAssertNil(warning(Retention(count: 600, days: 90)))
        XCTAssertNil(warning(Retention(days: 20)))
        XCTAssertEqual(TopicHistoryRetention.warning(saved: topic.retention, draft: Retention(days: 1)) { nil },
                       "Saving may delete older messages from this Mac.")
        let edit = TopicEdit(topic)
        edit.draft.retention.days = 1
        TopicEditor(model: app.model, engine: app.engine, edit: edit) { _ in }.save()
        XCTAssertTrue(app.history.isEmpty)
    }
}

import AppKit
import NtfyBarCore
import SwiftUI
import XCTest
@testable import NtfyBarApp

/// V — the panel and History show one history. T-02 — Settings' Save against changes made elsewhere.
@MainActor
final class PanelHistoryQATests: QACase {
    /// V-01: what History's menu, Undo and the panel change shows in the panel without a reload by hand.
    func test_V01_historyAndPanelStayEqual() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        for i in 1...3 { app.add("m\(i)") }
        let list = app.list(), host = QAHost(panel: list)
        defer { host.close() }
        var changes = app.engine.historyChanges, lines: [String] = []
        defer { evidence("then-steps.txt", lines.joined(separator: "\n")) }

        func step(_ what: String, _ act: () -> Void) {
            act()
            host.wait()
            let panel = Dictionary(uniqueKeysWithValues: list.messages.map { ($0.ntfy.id, $0.read) })
            lines.append("\(what): panel \(panel.sorted { $0.key < $1.key }), History \(app.history.sorted { $0.key < $1.key }), bell \(app.engine.panelUnread.reduce(0) { $0 + $1.count })")
            XCTAssertEqual(panel, app.history, what)
            XCTAssertGreaterThan(app.engine.historyChanges, changes, what)
            XCTAssertEqual(app.engine.panelUnread.reduce(0) { $0 + $1.count }, list.messages.filter { !$0.read }.count, what)
            changes = app.engine.historyChanges
        }
        /// The card menu History builds (HistoryWindow's own closures).
        func choose(_ title: String, _ id: String) {
            guard let m = app.engine.history.recent(limit: 200).first(where: { $0.ntfy.id == id }) else { return XCTFail("HARNESS: no \(id)") }
            let menu = MessageMenu.make(m, model: app.model, list: HistoryFilter(), inPanel: false,
                                        copy: { app.model.performer.copy(AppModel.copyText(m)) }, delete: { app.model.delete(m) })
            guard let at = menu.items.firstIndex(where: { $0.title == title }) else { return XCTFail("HARNESS: no menu item \(title)") }
            menu.performActionForItem(at: at)
        }

        step("History: Delete from History m3") { choose("Delete from History", "m3") }
        XCTAssertNil(app.history["m3"], "HARNESS: the menu item did not delete")
        step("History: Undo") { app.model.undo.undo() }
        step("History: Mark Read m2") { choose("Mark Read", "m2") }
        XCTAssertEqual(app.history["m2"], true)
        step("Panel: delete m1") { list.delete(list.messages.first { $0.ntfy.id == "m1" }!) }
        XCTAssertEqual(app.history, ["m3": false, "m2": true])
    }

    /// V-02: a topic left out of the panel still alerts, and History still lists it.
    func test_V02_topicLeftOutOfThePanelStillAlertsAndStaysInHistory() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        try app.engine.update { $0.topics[1].inPanel = false }
        let shown = app.add("shown"), hidden = app.add("hidden", topic: 1)
        func kinds(_ m: Message) -> [String] {
            app.engine.dispatcher.handle(m, config: app.engine.config, now: Date()).map { String(EffectPerformer.describe($0).prefix { $0 != " " }) }
        }
        let a = kinds(shown), b = kinds(hidden), list = app.list()
        let counted = app.engine.panelUnread.reduce(0) { $0 + $1.count }
        evidence("then-views.txt", "effects listed \(a), left out \(b)\nHistory \(app.history)\npanel \(list.messages.map(\.ntfy.id)), bell \(counted) of \(app.engine.unreadCount)")
        XCTAssertEqual(a, ["notify"])
        XCTAssertEqual(b, a, "a left-out topic alerts like any other")
        XCTAssertEqual(app.history, ["shown": false, "hidden": false])
        XCTAssertEqual(list.messages.map(\.ntfy.id), ["shown"])
        XCTAssertEqual(counted, 1)
        XCTAssertEqual(app.engine.unreadCount, 2)
    }

    /// T-02: Save in the topic editor keeps a mute and a panel choice made while it was open.
    func test_T02_saveKeepsMuteAndPanelChoiceMadeElsewhere() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        let id = app.topics[0].id, edits = SettingsEdits()
        edits.topicId = id
        let host = QAHost(TopicsTab(model: app.model, engine: app.engine, edits: edits), size: CGSize(width: 760, height: 900))
        defer { host.close() }
        let edit = edits.topic(id) { TopicEdit(app.engine.config.topics[0]) }

        app.engine.mute(id, until: .distantFuture)
        try app.engine.update { $0.topics[0].inPanel = false }
        host.wait()
        edit.draft.label = "Renamed"
        XCTAssertNil(edit.draft.mutedUntil, "HARNESS: the draft was taken before the mute")
        XCTAssertTrue(edit.draft.inPanel, "HARNESS: the draft was taken before the panel choice")
        host.wait()
        host.window.makeFirstResponder(nil)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            _ = host.window.performKeyEquivalent(with: NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                        windowNumber: host.window.windowNumber, context: nil, characters: "\r",
                                                                        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        }
        host.wait()

        let stored = app.store.loadConfig().topics[0]
        evidence("then-stored.txt", "label \(stored.label), mutedUntil \(String(describing: stored.mutedUntil)), inPanel \(stored.inPanel), editor: \(edit.done)\(edit.problem)")
        XCTAssertEqual(stored.label, "Renamed", "HARNESS: Return did not press Save")
        XCTAssertEqual(stored.mutedUntil, .distantFuture)
        XCTAssertFalse(stored.inPanel)
    }
}

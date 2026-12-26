import NtfyBarCore
import SwiftUI
import XCTest
@testable import NtfyBarApp

/// The Settings window keeps what its pages were in the middle of. No window opens.
@MainActor
final class SettingsWindowTests: XCTestCase {
    /// The sidebar builds a page anew each time it opens: an unsaved edit must still be there.
    func testUnsavedEditOutlivesALookAtAnotherPage() {
        let edits = SettingsEdits(), a = TopicConfig(serverId: UUID(), topic: "example-a", label: "A"), b = TopicConfig(serverId: UUID(), topic: "example-b", label: "B")
        edits.topic(a.id) { TopicEdit(a) }.draft.label = "Unsaved"
        XCTAssertEqual(edits.topic(a.id) { TopicEdit(a) }.draft.label, "Unsaved")
        XCTAssertEqual(edits.topic(b.id) { TopicEdit(b) }.draft.label, "B")
        XCTAssertEqual(edits.topic(a.id) { TopicEdit(a) }.draft.label, "A", "another item in the list drops the edit, as before")
    }

    func testEditStartsFromWhatIsStored() {
        var topic = TopicConfig(serverId: UUID(), topic: "example", label: "A")
        XCTAssertFalse(TopicEdit(topic).commandOn)
        topic.command = CommandSettings(command: "true")
        XCTAssertTrue(TopicEdit(topic).commandOn)
        XCTAssertEqual(TopicEdit(topic).mode, topic.planShape)

        let basic = ServerEdit(ServerConfig(url: "https://ntfy.example.com", auth: .basic(user: "example", pass: "secret")))
        XCTAssertEqual([basic.authType, basic.user, basic.pass, basic.token], ["basic", "example", "secret", ""])
        let token = ServerEdit(ServerConfig(url: "https://ntfy.example.com", auth: .token("tk_example")))
        XCTAssertEqual([token.authType, token.user, token.pass, token.token], ["token", "", "", "tk_example"])
    }

    /// `settingsTab` keeps its old values, and the sidebar tells pages apart by name.
    func testPagesKeepTheirNames() {
        XCTAssertEqual(SettingsPane.allCases.map(\.rawValue), ["general", "topics", "servers", "rules", "plugins", "about"])
        XCTAssertEqual(SettingsPane.allCases.map(\.label), ["General", "Topics", "Servers", "Rules", "Plugins", "About"])
        XCTAssertEqual(SettingsRoot.pageKey, "settingsTab")
    }

    // MARK: Cancel for a new item

    func testCancelledTopicIsGoneAndTheOneBeforeIsBack() throws { try cancels(\.newTopic, \.topicId, page: { m, e in AnyView(TopicsTab(model: m, engine: m.engine, edits: e)) }, ids: { $0.config.topics.map(\.id) }) {
        TopicEdit(TopicConfig(serverId: $0.config.servers[0].id, topic: "example-new", label: "Typed"), isNew: true)
    } }

    func testCancelledServerIsGoneAndTheOneBeforeIsBack() throws { try cancels(\.newServer, \.serverId, page: { m, e in AnyView(ServersTab(engine: m.engine, edits: e)) }, ids: { $0.config.servers.map(\.id) }) { _ in
        ServerEdit(ServerConfig(url: "https://typed.example"))
    } }

    func testCancelledRuleIsGoneAndTheOneBeforeIsBack() throws { try cancels(\.newRule, \.ruleId, page: { m, e in AnyView(RulesTab(engine: m.engine, edits: e)) }, ids: { $0.rules.rules.map(\.id) }) { _ in
        RuleEdit(Rule(name: "Typed"))
    } }

    /// The page in a window that is never shown; Escape is sent to it, once with nothing focused and once while a field is typed in.
    private func cancels<Edit>(_ new: SettingsEdits.New<Edit>, _ selection: SettingsEdits.Selection, page: (AppModel, SettingsEdits) -> AnyView,
                               ids: (Engine) -> [UUID], make: (Engine) -> Edit) throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntfybar-cancel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(directory: dir)
        try DemoData.write(to: store)
        try store.saveRules(RulesFile(rules: [Rule(name: "A"), Rule(name: "B")]))
        let model = AppModel(engine: try Engine(store: store)), edits = SettingsEdits()  // never started: nothing connects
        let all = ids(model.engine), stored = [try Data(contentsOf: store.configURL), try Data(contentsOf: store.rulesURL)]
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: page(model, edits))
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)  // else SwiftUI drops Escape in a field
        func wait() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        func field(_ view: NSView) -> NSTextField? { (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(field).first }

        for typing in [false, true] {
            edits[keyPath: selection] = all[1]
            wait()
            edits.add(new, selection) { make(model.engine) }
            wait()
            XCTAssertNil(edits[keyPath: selection])
            if typing { XCTAssertTrue(window.makeFirstResponder(try XCTUnwrap(field(window.contentView!)))) }
            wait()
            window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
            wait()
            XCTAssertNil(edits[keyPath: new], "Escape cancels, typing: \(typing)")
            XCTAssertEqual(edits[keyPath: selection], all[1])
        }
        XCTAssertEqual([try Data(contentsOf: store.configURL), try Data(contentsOf: store.rulesURL)], stored, "nothing was stored")

        // Another item picked meanwhile stays; one that is gone gives way to the first.
        edits.add(new, selection) { make(model.engine) }
        edits[keyPath: selection] = all[0]
        edits.cancel(new, selection, in: all)
        XCTAssertEqual(edits[keyPath: selection], all[0])
        edits[keyPath: selection] = all[1]
        edits.add(new, selection) { make(model.engine) }
        edits.cancel(new, selection, in: [all[0]])
        XCTAssertEqual(edits[keyPath: selection], all[0])
        window.contentView = nil
    }

    /// Says it is the key window without being shown.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }
}

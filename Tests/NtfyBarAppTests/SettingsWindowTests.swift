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

    func testServerEditorKeepsSignInAtItsSavedAddress() async throws {
        let old = try LoopbackHTTP(), next = try LoopbackHTTP()
        defer { old.stop(); next.stop() }
        let oldURL = try await old.start(), nextURL = try await next.start()
        let (engine, dir) = try makeEngine { config in
            config.servers = [ServerConfig(url: oldURL.absoluteString, auth: .token("tk_example"))]
            config.topics = [TopicConfig(serverId: config.servers[0].id, topic: "ntfybar-editor-example", label: "Example")]
        }
        defer { engine.stop(); try? FileManager.default.removeItem(at: dir) }
        let request = PublishRequest(topicId: engine.config.topics[0].id, message: "Example")
        _ = try await engine.publish(request, rateKey: nil)
        XCTAssertEqual(old.requests.first?.authorization, "Bearer tk_example")

        let edits = SettingsEdits(), server = engine.config.servers[0]
        edits.serverId = server.id
        let edit = edits.server(server.id) { ServerEdit(server) }
        let window = offscreen(ServersTab(engine: engine, edits: edits))
        defer { window.contentView = nil }
        edit.draft.url = nextURL.absoluteString
        XCTAssertEqual(edit.token, "")
        edit.draft.url = oldURL.absoluteString + "/path/"
        XCTAssertEqual(edit.token, "tk_example")
        edit.draft.url = nextURL.absoluteString
        try pressSave(window)
        if engine.config.servers[0].url == nextURL.absoluteString {
            _ = try await engine.publish(request, rateKey: nil)
        }
        XCTAssertNil(next.requests.first?.authorization)
        XCTAssertEqual(engine.config.servers[0].url, oldURL.absoluteString)
        XCTAssertNotNil(edit.error, "Return invokes Save and explains the missing sign-in")

        edit.token = "tk_example"
        try pressSave(window)
        _ = try await engine.publish(request, rateKey: nil)
        XCTAssertEqual(next.requests.filter { $0.method == "POST" }.map(\.authorization), ["Bearer tk_example"])

        edit.draft.url = oldURL.absoluteString
        edit.authType = "none"
        try pressSave(window)
        _ = try await engine.publish(request, rateKey: nil)
        XCTAssertEqual(old.requests.filter { $0.method == "POST" }.map(\.authorization), ["Bearer tk_example", nil])
    }

    func testServerEditorRestoresSavedPasswordAndCanSaveItForANewAddress() throws {
        let original = ServerConfig(url: "https://settings.example", auth: .basic(user: "example", pass: "password"))
        let (engine, dir) = try makeEngine { $0.servers = [original] }
        defer { engine.stop(); try? FileManager.default.removeItem(at: dir) }
        let edits = SettingsEdits()
        edits.serverId = original.id
        let edit = edits.server(original.id) { ServerEdit(original) }
        let window = offscreen(ServersTab(engine: engine, edits: edits))
        defer { window.contentView = nil }

        edit.draft.url = "HTTPS://SETTINGS.EXAMPLE:443/a/"
        XCTAssertEqual(edit.pass, "password")
        try pressSave(window)
        XCTAssertEqual(engine.config.servers[0].authorizationHeader(), original.authorizationHeader())

        edit.draft.url = "https://settings.example:8443"
        XCTAssertEqual(edit.pass, "")
        try pressSave(window)
        XCTAssertEqual(edit.error, "Enter the password for this address.")
        edit.user = "example"
        edit.pass = "password"
        try pressSave(window)
        XCTAssertEqual(engine.config.servers[0].loginFor, "https://settings.example:8443")
        XCTAssertEqual(engine.config.servers[0].authorizationHeader(), original.authorizationHeader())
    }

    func testEditedServerSavesAddressAndSignInTogether() throws {
        let original = ServerConfig(url: "https://settings.example", auth: .token("tk_original"))
        let (engine, dir) = try makeEngine { $0.servers = [original] }
        defer { engine.stop(); try? FileManager.default.removeItem(at: dir) }
        let edits = SettingsEdits()
        edits.serverId = original.id
        let edit = edits.server(original.id) { ServerEdit(original) }
        let window = offscreen(ServersTab(engine: engine, edits: edits))
        defer { window.contentView = nil }

        edit.draft.url = "https://settings.example/path"
        var external = engine.config
        external.servers[0].url = "https://other.example"
        external.servers[0].auth = .token("tk_other")
        try engine.store.saveConfig(external)
        try pressSave(window)
        XCTAssertEqual(engine.config.servers[0].url, "https://settings.example/path")
        XCTAssertEqual(engine.config.servers[0].authorizationHeader(), "Bearer tk_original")
    }

    func testServerEditorAsksForSignInAfterAnAddressOnlyFileEdit() throws {
        let original = ServerConfig(url: "https://settings.example", auth: .token("tk_original"))
        let (engine, dir) = try makeEngine { $0.servers = [original] }
        defer { engine.stop(); try? FileManager.default.removeItem(at: dir) }
        var external = engine.config
        external.servers[0].url = "https://other.example"
        try engine.store.saveConfig(external)
        engine.reloadFromDisk()
        let edits = SettingsEdits()
        edits.serverId = original.id
        let edit = edits.server(original.id) { ServerEdit(engine.config.servers[0]) }
        let window = offscreen(ServersTab(engine: engine, edits: edits))
        defer { window.contentView = nil }

        XCTAssertTrue(engine.config.servers[0].needsSignIn)
        XCTAssertTrue(edit.needsSignIn)
        XCTAssertEqual(edit.authType, "token")
        XCTAssertEqual(edit.token, "")
        try pressSave(window)
        XCTAssertEqual(edit.error, "Enter the access token for this address.")
    }

    func testOpenTopicSavesOnlyEditedFields() throws {
        let (engine, dir) = try makeEngine { config in
            config.servers = [ServerConfig(url: "https://settings.example")]
            config.topics = [TopicConfig(serverId: config.servers[0].id, topic: "example", label: "Original")]
        }
        defer { engine.stop(); try? FileManager.default.removeItem(at: dir) }
        let model = AppModel(engine: engine), edits = SettingsEdits()
        let topic = engine.config.topics[0]
        edits.topicId = topic.id
        let window = offscreen(TopicsTab(model: model, engine: engine, edits: edits))
        defer { window.contentView = nil }

        let edit = edits.topic(topic.id) { TopicEdit(topic) }
        try engine.update { $0.topics[0].retention.days = 45 }
        runMainLoop(10) { edit.draft.retention.days == 45 }
        XCTAssertEqual(edit.draft.retention.days, 45)
        edit.draft.label = "Edited"
        try engine.update {
            $0.topics[0].retention.days = 60
            $0.topics[0].inPanel = false
        }
        try pressSave(window)
        XCTAssertEqual(engine.config.topics[0].label, "Edited", "\(edit.problem) / \(edit.done) / \(edit.draft.label)")
        XCTAssertEqual(engine.config.topics[0].retention.days, 60)
        XCTAssertFalse(engine.config.topics[0].inPanel)
    }

    func testSaveKeepsAnotherPartOfTheSameSettingAndANewerPassword() throws {
        let base = TopicConfig(serverId: UUID(), topic: "example", label: "A")
        var draft = base, present = base
        draft.retention.count = 200
        present.retention.days = 7
        let merged = try SettingsEdits.Kept<TopicEdit>.merge(draft, basedOn: base, into: present)
        XCTAssertEqual([merged.retention.count, merged.retention.days], [200, 7])

        let server = ServerConfig(url: "https://settings.example", auth: .token("tk_old"))
        let (engine, dir) = try makeEngine { $0.servers = [server] }
        defer { engine.stop(); try? FileManager.default.removeItem(at: dir) }
        let edits = SettingsEdits()
        edits.serverId = server.id
        let edit = edits.server(server.id) { ServerEdit(server) }
        let window = offscreen(ServersTab(engine: engine, edits: edits))
        defer { window.contentView = nil }
        edit.draft.url = "https://settings.example/path"
        try engine.update { $0.servers[0].auth = .token("tk_new") }
        try pressSave(window)
        XCTAssertEqual(engine.config.servers[0].url, "https://settings.example/path")
        XCTAssertEqual(engine.config.servers[0].authorizationHeader(), "Bearer tk_new")
    }

    func testAnOpenPriorityTableIsNotAnUnsavedEdit() {
        let edit = TopicEdit(TopicConfig(serverId: UUID(), topic: "example", label: "A"))
        edit.mode = .custom
        XCTAssertTrue(edit.isClean)
    }

    func testCustomPriorityRowsUseThePresentPlan() {
        let ordinary = AlertBand(show: .notification, timeoutSec: 7, sound: "Pop")
        let important = AlertBand(show: .both, timeoutSec: 15, sound: "Ping")
        for threshold in [4, 5, 6] {
            var topic = TopicConfig(serverId: UUID(), topic: "notes", label: "Notes")
            topic.alerts = Dictionary(uniqueKeysWithValues: (1...5).map { (String($0), $0 >= threshold ? important : ordinary) })
            let edit = TopicEdit(topic)
            edit.useCustomPlan()
            XCTAssertEqual(edit.mode, .custom)
            XCTAssertEqual((1...5).map(edit.draft.band), (1...5).map { $0 >= threshold ? important : ordinary })
            XCTAssertTrue(edit.isClean)
            edit.useImportantPlan(4)
            XCTAssertEqual(edit.mode, .important(minPriority: 4))
            XCTAssertEqual(edit.draft.band(4), topic.band(5))
            XCTAssertEqual(edit.draft.band(3), ordinary)
        }
    }

    func testTopicMuteAndPanelChoiceSurviveSaveDiscardAndKeepingTheEditInEitherOrder() throws {
        for changeFirst in [false, true] {
            for action in ["Save", "Discard Edit", "Keep"] {
                let (engine, dir) = try makeEngine { config in
                    let server = ServerConfig(url: "http://127.0.0.1:1")
                    config.servers = [server]
                    config.topics = [TopicConfig(serverId: server.id, topic: "notes", label: "Notes")]
                }
                defer { engine.stop(); try? FileManager.default.removeItem(at: dir) }
                let model = AppModel(engine: engine), edits = model.settingsEdits
                model.restoreDrafts()
                let topic = engine.config.topics[0]
                edits.topicId = topic.id
                let edit = edits.topic(topic.id) { TopicEdit(topic) }
                let window = offscreen(TopicsTab(model: model, engine: engine, edits: edits))
                let assistive = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
                NSApp.accessibilitySetValue(true, forAttribute: assistive)
                defer {
                    NSApp.accessibilitySetValue(false, forAttribute: assistive)
                    window.contentView = nil
                }

                if !changeFirst { edit.draft.label = "Edited" }
                engine.mute(topic.id, until: .distantFuture)
                try engine.update { $0.topics[0].inPanel = false }
                waitForEditor()
                if changeFirst {
                    XCTAssertTrue(edit.isClean)
                    XCTAssertNil(button("Discard Edit", in: window.contentView!))
                    edit.draft.label = "Edited"
                }
                waitForEditor()
                if action == "Keep" {
                    model.saveDrafts()
                    let reopened = AppModel(engine: try Engine(store: engine.store))
                    reopened.restoreDrafts()
                    let restored = reopened.settingsEdits.topic(topic.id) { TopicEdit(reopened.engine.config.topics[0]) }
                    XCTAssertEqual(restored.draft.label, "Edited")
                    XCTAssertEqual(reopened.engine.config.topics[0].mutedUntil, .distantFuture)
                    XCTAssertFalse(reopened.engine.config.topics[0].inPanel)
                    let reopenedWindow = offscreen(TopicsTab(model: reopened, engine: reopened.engine, edits: reopened.settingsEdits))
                    defer { reopenedWindow.contentView = nil; reopened.engine.stop() }
                    try pressSave(reopenedWindow)
                    XCTAssertEqual(reopened.engine.config.topics[0].label, "Edited")
                    XCTAssertEqual(reopened.engine.config.topics[0].mutedUntil, .distantFuture)
                    XCTAssertFalse(reopened.engine.config.topics[0].inPanel)
                } else {
                    _ = try XCTUnwrap(button(action, in: window.contentView!)).perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
                    XCTAssertEqual(engine.config.topics[0].label, action == "Save" ? "Edited" : "Notes")
                }
                XCTAssertEqual(engine.config.topics[0].mutedUntil, .distantFuture)
                XCTAssertFalse(engine.config.topics[0].inPanel)
                waitForEditor()
                _ = try XCTUnwrap(button("Unmute", in: window.contentView!)).perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
                XCTAssertNil(engine.config.topics[0].mutedUntil)
                XCTAssertFalse(engine.config.topics[0].inPanel)
            }
        }
    }

    func testServerConnectionValidationMatchesSave() async throws {
        let (engine, dir) = try makeEngine { $0.servers = [ServerConfig(url: "https://old.example")] }
        defer { try? FileManager.default.removeItem(at: dir) }
        let edit = ServerEdit(engine.config.servers[0])
        let editor = ServerEditor(engine: engine, edit: edit) { _ in }
        let window = offscreen(editor)
        defer { window.contentView = nil }
        edit.draft.url = "https://new.example"
        for (type, message) in [("basic", "Enter the password for this address."), ("token", "Enter the access token for this address.")] {
            edit.authType = type
            await edit.testConnection { _ in XCTFail("Incomplete sign-in was sent"); return .ok }
            XCTAssertEqual(edit.error, message)
            try pressSave(window)
            XCTAssertEqual(edit.error, message)
            XCTAssertEqual(engine.config.servers[0].url, "https://old.example")
        }
        edit.draft.url = "not a URL"
        await edit.testConnection { _ in XCTFail("Invalid address was sent"); return .ok }
        XCTAssertEqual(edit.error, "That is not a server address. Example: https://ntfy.example")
    }

    func testAKeptSignInWithAnEmptyPasswordStillSaves() throws {
        let edit = ServerEdit(ServerConfig(url: "https://home.example", auth: .basic(user: "me", pass: "")))
        edit.draft.url += "/ntfy"
        XCTAssertEqual(edit.validatedServer(invalidURL: "")?.auth, .basic(user: "me", pass: ""))
        XCTAssertNil(edit.error)
    }

    func testServerConnectionDropsAnOlderAnswerEvenAfterRevertingTheEdit() async {
        let edit = ServerEdit(ServerConfig(url: "https://home.example", auth: .token("tk_example")))
        await edit.testConnection { request in
            XCTAssertTrue(edit.isTesting)
            XCTAssertEqual(request.authorizationHeader(), "Bearer tk_example")
            await edit.testConnection { _ in XCTFail("Second request started"); return .ok }
            edit.token = "tk_other"
            edit.token = "tk_example"
            return .forbidden
        }
        XCTAssertFalse(edit.isTesting)
        XCTAssertNil(edit.connectionResult)
        await edit.testConnection { _ in .ok }
        XCTAssertEqual(edit.connectionResult, .ok)
        edit.draft.url += "/ntfy"
        XCTAssertNil(edit.connectionResult)
        await edit.testConnection { _ in
            edit.clearConnectionResult()
            return .ok
        }
        XCTAssertNil(edit.connectionResult)
        XCTAssertFalse(edit.isTesting)
    }

    func testTestConnectionButtonUsesEnabledTopicsAndClearsWhenAnotherServerIsChosen() async throws {
        let origin = try LoopbackHTTP()
        defer { origin.stop() }
        let url = try await origin.start()
        let server = ServerConfig(url: url.absoluteString, auth: .token("tk_saved"))
        let other = ServerConfig(url: "http://127.0.0.1:1")
        let (engine, dir) = try makeEngine { config in
            config.servers = [server, other]
            let notes = TopicConfig(serverId: server.id, topic: "notes", label: "Notes")
            var home = TopicConfig(serverId: server.id, topic: "home", label: "Home")
            home.enabled = false
            config.topics = [notes, home, TopicConfig(serverId: other.id, topic: "other", label: "Other")]
        }
        defer { try? FileManager.default.removeItem(at: dir) }
        let edits = SettingsEdits()
        edits.serverId = server.id
        let edit = edits.server(server.id) { ServerEdit(server) }
        edit.token = "tk_draft"
        let window = offscreen(ServersTab(engine: engine, edits: edits))
        let assistive = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApp.accessibilitySetValue(true, forAttribute: assistive)
        defer {
            NSApp.accessibilitySetValue(false, forAttribute: assistive)
            window.contentView = nil
        }
        waitForEditor()
        _ = try XCTUnwrap(button("Test Connection", in: window.contentView!)).perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
        let deadline = ContinuousClock.now + .seconds(2)
        while edit.connectionResult == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(edit.connectionResult, .ok)
        XCTAssertEqual(origin.requests.map(\.authorization), ["Bearer tk_draft"])
        XCTAssertEqual(origin.requests.first?.target.split(separator: "?").first, "/notes/json")
        XCTAssertEqual(engine.config.server(server.id)?.auth, .token("tk_saved"))
        edits.serverId = other.id
        waitForEditor()
        XCTAssertNil(edit.connectionResult)
    }

    func testServerBarFitsEnglishAndChineseWithRoomForLongerButtons() throws {
        let (engine, dir) = try makeEngine { _ in }
        defer { try? FileManager.default.removeItem(at: dir) }
        let edit = ServerEdit(engine.config.servers[0])
        edit.draft.url += "/ntfy"
        let editor = ServerEditor(engine: engine, edit: edit, onRemove: {}) { _ in }
        _ = NSApplication.shared
        func checkWidth() {
            let width = NSHostingView(rootView: editor.saveBar.fixedSize()).fittingSize.width
            XCTAssertLessThanOrEqual(width * 1.3, SettingsWindow.size.width - 220)
        }
        checkWidth()
        try withLanguage(["Test Connection": "测试连接", "Remove Server…": "移除服务器…", "Save": "保存"]) { checkWidth() }
    }

    func testSettingsNoticeRoutesToServersWithoutAMessage() {
        XCTAssertEqual(Notifier.settingsPane(for: "ntfybar.settings"), .servers)
        XCTAssertNil(Notifier.settingsPane(for: Notifier.messageCategory))
        XCTAssertNil(Notifier.settingsPane(for: Notifier.summaryCategory))
    }

    func testOpenRuleSavesOnlyEditedFields() throws {
        let (engine, dir) = try makeEngine { _ in }
        defer { engine.stop(); try? FileManager.default.removeItem(at: dir) }
        let rule = Rule(name: "Original")
        try engine.updateRules { $0 = [rule] }
        let edits = SettingsEdits()
        edits.ruleId = rule.id
        let window = offscreen(RulesTab(engine: engine, edits: edits))
        defer { window.contentView = nil }

        let edit = edits.rule(rule.id) { RuleEdit(rule) }
        try engine.updateRules { $0[0].matchMode = .any }
        runMainLoop(10) { edit.draft.matchMode == .any }
        XCTAssertEqual(edit.draft.matchMode, .any)
        edit.draft.name = "Edited"
        var external = engine.rules
        external.rules[0].enabled = false
        external.rules[0].conditions = [RuleStep("builtin.hasClick")]
        try engine.store.saveRules(external)
        try pressSave(window)
        XCTAssertEqual(engine.rules.rules[0].name, "Edited", "\(edit.status) / \(edit.draft.name)")
        XCTAssertEqual(engine.rules.rules[0].conditions, external.rules[0].conditions)
        XCTAssertFalse(engine.rules.rules[0].enabled)
    }

    func testCleanServerEditorFollowsStoredSignIn() throws {
        let (engine, dir) = try makeEngine { $0.servers = [ServerConfig(url: "https://settings.example")] }
        defer { engine.stop(); try? FileManager.default.removeItem(at: dir) }
        let edits = SettingsEdits(), server = engine.config.servers[0]
        edits.serverId = server.id
        let window = offscreen(ServersTab(engine: engine, edits: edits))
        defer { window.contentView = nil }
        let edit = edits.server(server.id) { ServerEdit(server) }
        edit.authType = "token"
        edit.token = "tk_draft"
        edit.authType = "none"
        try engine.update { $0.servers[0].auth = .token("tk_example_new") }
        runMainLoop(10) { edit.token == "tk_example_new" }
        XCTAssertEqual(edits.server(server.id) { ServerEdit(engine.config.servers[0]) }.token, "tk_example_new")
    }

    private func makeEngine(configure: (inout Config) -> Void) throws -> (Engine, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntfybar-editor-\(UUID().uuidString)")
        let store = ConfigStore(directory: dir)
        var config = Config()
        configure(&config)
        try store.saveConfig(config)
        return (try Engine(store: store), dir)
    }

    private func offscreen(_ view: some View) -> NSWindow {
        _ = NSApplication.shared
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        waitForEditor()
        return window
    }

    private func waitForEditor() { runMainLoop(0.1) }

    private func pressSave(_ window: NSWindow) throws {
        waitForEditor()
        window.makeFirstResponder(nil)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            _ = window.performKeyEquivalent(with: try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                                 windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)))
        }
        waitForEditor()
    }

    // MARK: Discard Edit

    func testDiscardedTopicEditIsGone() throws {
        try discards({ m in AnyView(TopicsTab(model: m, engine: m.engine, edits: m.settingsEdits)) }, edit: { m in
            let topic = m.engine.config.topics[0], edit = m.settingsEdits.topic(topic.id) { TopicEdit(topic) }
            m.settingsEdits.topicId = topic.id
            edit.draft.label = "Edited"
            edit.commandOn = !edit.commandOn
        }, changeStored: { m in try m.engine.update { $0.topics[0].label = "Stored" } }, isStored: { m in
            let edit = m.settingsEdits.topic(m.engine.config.topics[0].id) { TopicEdit(m.engine.config.topics[0]) }
            return edit.draft == m.engine.config.topics[0] && edit.draft.label == "Stored" && edit.isClean
        })
    }

    func testDiscardedServerEditIsGone() throws {
        try discards({ m in AnyView(ServersTab(engine: m.engine, edits: m.settingsEdits)) }, edit: { m in
            let server = m.engine.config.servers[0], edit = m.settingsEdits.server(server.id) { ServerEdit(server) }
            m.settingsEdits.serverId = server.id
            (edit.authType, edit.user, edit.pass) = ("basic", "someone", "typed-example")
        }, changeStored: { m in try m.engine.update { $0.servers[0].url = "https://stored.invalid" } }, isStored: { m in
            let server = m.engine.config.servers[0], edit = m.settingsEdits.server(server.id) { ServerEdit(server) }
            return edit.draft == server && server.url == "https://stored.invalid" && edit.authType == "none" && edit.user.isEmpty && edit.pass.isEmpty && edit.isClean
        })
    }

    func testDiscardedRuleEditIsGone() throws {
        try discards({ m in AnyView(RulesTab(engine: m.engine, edits: m.settingsEdits)) }, edit: { m in
            let rule = m.engine.rules.rules[0], edit = m.settingsEdits.rule(rule.id) { RuleEdit(rule) }
            m.settingsEdits.ruleId = rule.id
            edit.draft.name = "Edited"
        }, changeStored: { m in try m.engine.updateRules { $0[0].name = "Stored" } }, isStored: { m in
            let edit = m.settingsEdits.rule(m.engine.rules.rules[0].id) { RuleEdit(m.engine.rules.rules[0]) }
            return edit.draft == m.engine.rules.rules[0] && edit.draft.name == "Stored" && edit.isClean
        })
    }

    /// An edit that came back after a quit: one click brings back what is stored by now, and the next start has nothing to bring back.
    private func discards(_ page: (AppModel) -> AnyView, edit: (AppModel) -> Void, changeStored: (AppModel) throws -> Void, isStored: (AppModel) -> Bool) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntfybar-discard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(directory: dir), drafts = dir.appendingPathComponent("drafts.json")
        try DemoData.write(to: store)
        try store.saveRules(RulesFile(rules: [Rule(name: "A")]))
        func start() throws -> AppModel {  // the engine is never started: nothing connects
            let model = AppModel(engine: try Engine(store: store))
            model.restoreDrafts()
            return model
        }
        let first = try start()
        edit(first)
        first.saveDrafts()
        XCTAssertTrue(FileManager.default.fileExists(atPath: drafts.path))

        let model = try start(), window = offscreen(page(model)), assistive = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        // SwiftUI builds its accessibility elements only for an assistive app.
        NSApp.accessibilitySetValue(true, forAttribute: assistive)
        defer {
            NSApp.accessibilitySetValue(false, forAttribute: assistive)
            window.contentView = nil
        }
        try changeStored(model)
        waitForEditor()
        XCTAssertFalse(isStored(model), "the edit is back")
        XCTAssertNotNil(button("Save", in: window.contentView!), "the search finds buttons")
        _ = try XCTUnwrap(button("Discard Edit", in: window.contentView!)).perform(#selector(NSAccessibilityProtocol.accessibilityPerformPress))
        waitForEditor()
        XCTAssertTrue(isStored(model))
        XCTAssertNil(button("Discard Edit", in: window.contentView!), "nothing left to discard")
        model.saveDrafts()
        XCTAssertFalse(FileManager.default.fileExists(atPath: drafts.path))
    }

    /// SwiftUI's accessibility elements answer the selectors without declaring the protocol.
    private func button(_ label: String, in view: NSView) -> NSObject? {
        func value(_ element: NSObject, _ name: String) -> Any? {
            element.responds(to: Selector(name)) ? element.perform(Selector(name))?.takeUnretainedValue() : nil
        }
        func find(_ element: NSObject) -> NSObject? {
            if value(element, "accessibilityRole") as? String == "AXButton",
               [value(element, "accessibilityLabel"), value(element, "accessibilityTitle")].contains(where: { $0 as? String == label }) { return element }
            return (value(element, "accessibilityChildren") as? [NSObject])?.lazy.compactMap(find).first
        }
        return find(view)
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
        func wait() { runMainLoop(0.1) }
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

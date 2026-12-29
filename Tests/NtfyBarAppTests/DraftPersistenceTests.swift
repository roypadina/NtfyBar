import Foundation
import Testing
import NtfyBarCore
@testable import NtfyBarApp

@MainActor
struct DraftPersistenceTests {
    @Test func restoresPublishAndSettingsDraftsWithTheirBases() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let server = ServerConfig(url: "https://original.example", auth: .token("saved-example-token"))
        let topic = TopicConfig(serverId: server.id, topic: "example", label: "Original")
        let rule = Rule(name: "Original")
        var config = Config()
        config.servers = [server]
        config.topics = [topic]
        try store.saveConfig(config)
        try store.saveRules(RulesFile(rules: [rule]))

        let model = try makeModel(store)
        let file = store.directory.appendingPathComponent("example.txt")
        model.publishDraft.message = "Unsent example"
        _ = model.publishDraft.addFiles([file])
        model.publishDraft.title = "Draft title"
        model.publishDraft.tags = "draft, example"
        model.publishDraft.priority = 5
        model.publishDraft.topicId = topic.id
        let edits = model.settingsEdits
        edits.topicId = topic.id
        let topicEdit = edits.topic(topic.id) { TopicEdit(topic) }
        topicEdit.draft.label = "Edited label"
        topicEdit.mode = .custom
        topicEdit.commandOn = true
        edits.add(\.newTopic, \.topicId) { TopicEdit(TopicConfig(serverId: server.id, topic: "", label: ""), isNew: true) }
        edits.newTopic?.draft.topic = "new-example"
        edits.ruleId = rule.id
        edits.rule(rule.id) { RuleEdit(rule) }.draft.name = "Edited rule"
        edits.add(\.newRule, \.ruleId) { RuleEdit(Rule(name: "")) }
        edits.newRule?.draft.name = "New draft rule"
        edits.serverId = server.id
        let serverEdit = edits.server(server.id) { ServerEdit(server) }
        serverEdit.draft.url = "https://changed.example"
        serverEdit.token = "unsaved-example-token"
        edits.add(\.newServer, \.serverId) { ServerEdit(ServerConfig(url: "https://")) }
        edits.newServer?.draft.url = "https://new.example"
        edits.newServer?.authType = "basic"
        edits.newServer?.user = "example-user"
        edits.newServer?.pass = "unsaved-example-password"
        model.saveDrafts()

        let data = try Data(contentsOf: draftsURL(store))
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains("saved-example-token"))
        #expect(!json.contains("unsaved-example-token"))
        #expect(!json.contains("unsaved-example-password"))
        let attributes = try FileManager.default.attributesOfItem(atPath: draftsURL(store).path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)

        config.topics[0].enabled = false
        config.servers[0].auth = .token("latest-example-token")
        try store.saveConfig(config)
        var changedRule = rule
        changedRule.enabled = false
        try store.saveRules(RulesFile(rules: [changedRule]))
        let reopened = try makeModel(store)
        #expect(reopened.publishDraft.message.isEmpty)
        #expect(FileManager.default.fileExists(atPath: draftsURL(store).path))
        reopened.restoreDrafts()
        #expect(!FileManager.default.fileExists(atPath: draftsURL(store).path))
        #expect(reopened.publishDraft.batch.items == [.text("Unsent example"), .file(file)])
        #expect(reopened.publishDraft.title == "Draft title")
        #expect(reopened.publishDraft.tags == "draft, example")
        #expect(reopened.publishDraft.priority == 5)
        #expect(reopened.publishDraft.topicId == topic.id)
        let restored = reopened.settingsEdits
        #expect(restored.newTopic?.isNew == true)
        #expect(restored.newTopic?.draft.topic == "new-example")
        #expect(restored.newRule?.draft.name == "New draft rule")
        #expect(restored.newServer?.draft.url == "https://new.example")
        #expect(restored.newServer?.authType == "basic")
        #expect(restored.newServer?.user == "example-user")
        #expect(restored.newServer?.pass == "")
        restored.cancel(\.newTopic, \.topicId, in: [UUID(), topic.id])
        restored.cancel(\.newRule, \.ruleId, in: [UUID(), rule.id])
        restored.cancel(\.newServer, \.serverId, in: [UUID(), server.id])
        #expect(restored.topicId == topic.id)
        #expect(restored.ruleId == rule.id)
        #expect(restored.serverId == server.id)
        let restoredTopic = restored.topic(topic.id) { TopicEdit(config.topics[0]) }
        #expect(restoredTopic.mode == .custom)
        #expect(restoredTopic.commandOn)
        let merged = try SettingsEdits.Kept<TopicEdit>.merge(restoredTopic.draft, basedOn: restoredTopic.base, into: config.topics[0])
        #expect(merged.label == "Edited label")
        #expect(!merged.enabled)
        let restoredRule = restored.rule(rule.id) { RuleEdit(changedRule) }
        let mergedRule = try SettingsEdits.Kept<RuleEdit>.merge(restoredRule.draft, basedOn: restoredRule.base, into: changedRule)
        #expect(mergedRule.name == "Edited rule")
        #expect(!mergedRule.enabled)
        let restoredServer = restored.server(server.id) { ServerEdit(config.servers[0]) }
        #expect(restoredServer.draft.url == "https://changed.example")
        #expect(restoredServer.base == config.servers[0])
        #expect(restoredServer.token == "")
    }

    @Test func cleansEmptyOrUnreadableDraftsAndKeepsReadableParts() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let model = try makeModel(store)
        try Data("{".utf8).write(to: draftsURL(store))
        model.restoreDrafts()
        #expect(!FileManager.default.fileExists(atPath: draftsURL(store).path))
        try Data("""
        {"publish":{"message":"example","files":[],"title":"","tags":"","priority":3},
         "topics":{"existing":false},"rules":false,"report":[]}
        """.utf8).write(to: draftsURL(store))
        model.restoreDrafts()
        #expect(model.publishDraft.message == "example")
        #expect(!FileManager.default.fileExists(atPath: draftsURL(store).path))
        model.saveDrafts()
        #expect(FileManager.default.fileExists(atPath: draftsURL(store).path))
        model.publishDraft.message = ""
        model.publishDraft.title = "Only a title"
        let server = try #require(model.engine.config.servers.first)
        _ = model.settingsEdits.server(server.id) { ServerEdit(server) }
        model.saveDrafts()
        #expect(!FileManager.default.fileExists(atPath: draftsURL(store).path))
    }

    @Test func restoresUsernameAtANewServerAddress() {
        let base = ServerConfig(url: "https://original.example", auth: .basic(user: "example-user", pass: "original-password"))
        let edit = ServerEdit(base)
        edit.draft.url = "https://new.example"
        edit.user = "example-user"
        edit.pass = "replacement-password"

        let restored = ServerEdit(edit.stored(isNew: false), base: base)
        #expect(restored.draft.url == "https://new.example")
        #expect(restored.authType == "basic")
        #expect(restored.user == "example-user")
        #expect(restored.pass.isEmpty)
        #expect(restored.needsSignIn)
    }

    @Test func dropsAnEditWhenTheSavedServerIsGone() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let server = ServerConfig(url: "https://server.example")
        var config = Config()
        config.servers = [server]
        try store.saveConfig(config)
        let model = try makeModel(store)
        model.settingsEdits.serverId = server.id
        model.settingsEdits.server(server.id) { ServerEdit(server) }.draft.url = "https://edited.example"
        model.saveDrafts()
        #expect(FileManager.default.fileExists(atPath: draftsURL(store).path))

        config.servers = []
        try store.saveConfig(config)
        let reopened = try makeModel(store)
        reopened.restoreDrafts()
        #expect(reopened.settingsEdits.serverId == nil)
        #expect(reopened.settingsEdits.newServer == nil)
        reopened.saveDrafts()
        #expect(!FileManager.default.fileExists(atPath: draftsURL(store).path))
    }

    @Test func anUnsentReportComesBackWithItsChoicesUntilItIsSentOrCleared() throws {
        let store = makeStore(), suite = "FeedbackDraftTests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        FeedbackDraft.defaults = defaults
        defer {
            FeedbackDraft.defaults = .standard
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: store.directory)
        }
        let app = FeedbackApp(name: "Example", slug: "example", repo: "")
        func openedForm() -> FeedbackFormModel {  // what the window does; nothing but the preferences links two of them
            let form = FeedbackFormModel(app: app, kind: .bug)
            form.keepDraft()
            return form
        }
        let typed = openedForm()
        typed.title = "Example title"
        typed.details = "Example details"
        typed.includeDiagnostics = false
        typed.includeLog = true
        let back = openedForm()  // no quit in between: a crash loses nothing either
        #expect([back.title, back.details] == ["Example title", "Example details"])
        #expect([back.includeDiagnostics, back.includeLog] == [false, true])
        FeedbackFormModel(app: app, kind: .bug).title = "Picture"
        #expect(FeedbackDraft.stored?.title == "Example title", "a form without the window leaves the draft alone")

        back.title = "Newer"
        typed.dropSentDraft()
        #expect(FeedbackDraft.stored?.title == "Newer", "the older report was sent: the newer text stays")
        back.dropSentDraft()
        #expect(FeedbackDraft.stored == nil)
        back.title = "Again"
        back.title = ""
        back.details = ""
        #expect(FeedbackDraft.stored == nil, "cleared by the user")

        // 1.16.3 left the text in drafts.json, without the choices.
        try store.ensureDirectory()
        try Data(#"{"report":{"title":"Old title","details":"Old details"}}"#.utf8).write(to: draftsURL(store))
        let model = try makeModel(store)
        model.restoreDrafts()
        let old = openedForm()
        #expect([old.title, old.details] == ["Old title", "Old details"])
        #expect([old.includeDiagnostics, old.includeLog] == [false, false], "a choice nobody stored sends nothing extra")
        model.saveDrafts()
        #expect(!FileManager.default.fileExists(atPath: draftsURL(store).path))
        #expect(openedForm().title == "Old title")
    }

    @Test func quitBeforeTheDraftsWereReadKeepsThem() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let model = try makeModel(store)
        model.publishDraft.message = "Unsent example"
        model.saveDrafts()
        try makeModel(store).saveDrafts()  // ends before the start got to restoreDrafts()
        #expect(FileManager.default.fileExists(atPath: draftsURL(store).path))
    }

    @Test func anEditOfARemovedTopicIsNotKept() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var config = Config()
        let topic = TopicConfig(serverId: config.servers[0].id, topic: "example", label: "Example")
        config.topics = [topic]
        try store.saveConfig(config)
        let model = try makeModel(store)
        model.settingsEdits.topic(topic.id) { TopicEdit(topic) }.draft.label = "Edited"
        try model.engine.removeTopic(topic.id)
        model.saveDrafts()
        #expect(!FileManager.default.fileExists(atPath: draftsURL(store).path))
    }

    private func makeStore() -> ConfigStore {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory())
        return ConfigStore(directory: root.appendingPathComponent(UUID().uuidString))
    }

    private func makeModel(_ store: ConfigStore) throws -> AppModel {
        let model = AppModel(engine: try Engine(store: store))
        if !FileManager.default.fileExists(atPath: draftsURL(store).path) { model.restoreDrafts() }
        return model
    }

    private func draftsURL(_ store: ConfigStore) -> URL {
        store.directory.appendingPathComponent("drafts.json")
    }
}

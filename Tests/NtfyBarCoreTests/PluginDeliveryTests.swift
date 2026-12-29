import Foundation
import SQLite3
import Testing
@testable import NtfyBarCore

@MainActor
struct PluginDeliveryTests {
    let dir = tempDir()
    let id = "com.example.card"
    let host = uniqueHost()
    let topic = "ntfybar-tests"

    func engine() throws -> Engine {
        let (engine, _) = try makeQAEngine(dir: dir, host: host, topic: topic, topicId: UUID())
        return engine
    }

    func localPackage(_ engine: Engine, in folder: URL, permissions: [String], script: String) throws -> PluginManager.Package {
        let path = try writePackage(folder, id: id, permissions: permissions, script: script)
        try engine.update { $0.plugins.localFolders = [path.path] }
        engine.reloadPlugins()
        return try #require(engine.plugins.package(id))
    }

    @Test func providerIDsBelongToTheirPackage() throws {
        let engine = try engine()
        let parent = "com.example.branch"
        let child = parent + ".child"
        let providers = """
            [{"id":"\(parent).act","kind":"action","name":"Act","description":"Act","function":"act"},
             {"id":"\(child).act","kind":"action","name":"Other","description":"Other","function":"act"}]
            """
        _ = try writePackage(engine.store.pluginsDirectory, id: parent, providers: providers)
        _ = try writePackage(engine.store.pluginsDirectory, id: child)
        try engine.update { $0.plugins.grants[parent] = PluginGrant(permissions: [], source: "installed") }
        engine.reloadPlugins()
        let package = try #require(engine.plugins.package(parent))
        #expect(package.state == .active)
        #expect(package.errors.contains { $0.contains(child + ".act") })
        #expect(engine.dispatcher.rules.registry.descriptors[child + ".act"] == nil)
        #expect(engine.dispatcher.rules.registry.descriptors[parent + ".act"]?.packageId == parent)
    }

    @Test func providersReceiveOnlyDeclaredParams() throws {
        let engine = try engine()
        let providers = """
            [{"id":"\(id).check","kind":"condition","name":"Check","description":"Check","function":"check",
              "params":[{"key":"label","label":"Label","kind":"text"}]},
             {"id":"\(id).act","kind":"action","name":"Show","description":"Show","function":"act",
              "params":[{"key":"label","label":"Label","kind":"text"}]}]
            """
        let script = """
            function check(ctx, p) { return p.label === 'visible' && Object.keys(p).length === 1; }
            function act(ctx, p) { return {popup: {title: Object.keys(p).length === 1 ? p.label : 'extra keys'}}; }
            """
        let folder = try writePackage(tempDir(), id: id, permissions: ["ui"], script: script, providers: providers)
        try engine.update { $0.plugins.localFolders = [folder.path] }
        engine.reloadPlugins()
        try engine.consent(to: #require(engine.plugins.package(id)))
        let params: Params = ["label": .string("visible"), "previous": .string("extra")]
        let card = PluginCard(providerId: id + ".act", params: params)
        try engine.update {
            $0.topics[0].popup.card = card
            $0.topics[0].alerts["3"] = AlertBand(show: .popup)
        }
        let topic = engine.config.topics[0]
        let message = makeMessage(topicId: topic.id)
        let ctx = ProviderContext(message: message, topic: topic, config: engine.config)
        let registry = engine.dispatcher.rules.registry
        #expect(try registry.evaluate(id + ".check", ctx, params))
        let effects = engine.dispatcher.plan(message, topic: topic, config: engine.config)
        let titles = effects.compactMap { if case let .pluginPopup(r) = $0 { r.spec.title } else { nil } }
        #expect(titles == ["visible"])
        #expect(engine.store.loadConfig().topics[0].popup.card?.params == params)
    }

    @Test func newLocalSourceStartsWithEmptyStorage() throws {
        let engine = try engine()
        let script = """
            function act(ctx) { return undefined; }
            function save(ctx, p) { return ntfy.storage.set('key', p.value || 'old'); }
            function empty(ctx) { return ntfy.storage.get('key') === undefined; }
            """
        let original = try localPackage(engine, in: tempDir(), permissions: ["storage"], script: script)
        try engine.consent(to: original)
        let topic = engine.config.topics[0]
        let ctx = ProviderContext(message: makeMessage(topicId: topic.id), topic: topic, config: engine.config)
        #expect(try engine.plugins.runtime(id)?.condition("save", ctx: ctx, params: [:]) == true)
        try engine.setPermission(.storage, pluginId: id, granted: false)
        try engine.setPermission(.storage, pluginId: id, granted: true)
        #expect(try engine.plugins.runtime(id)?.condition("empty", ctx: ctx, params: [:]) == false)

        let replacement = try localPackage(engine, in: tempDir(), permissions: ["storage"], script: script)
        try engine.consent(to: replacement)
        #expect(try engine.plugins.runtime(id)?.condition("empty", ctx: ctx, params: [:]) == true)
        let previous = PluginStorage.previousFile(in: engine.pluginDataDirectory, pluginId: id)
        #expect(try FileManager.default.attributesOfItem(atPath: previous.path)[.posixPermissions] as? Int == 0o600)
        #expect(PluginStorage(directory: engine.pluginDataDirectory, pluginId: id + ".previous").get("key") == nil)
        try engine.consent(to: replacement)
        #expect(try engine.plugins.runtime(id)?.condition("save", ctx: ctx, params: ["value": .string("newer")]) == true)
        let newest = try localPackage(engine, in: tempDir(), permissions: ["storage"], script: script)
        try engine.consent(to: newest)
        #expect(try engine.plugins.runtime(id)?.condition("empty", ctx: ctx, params: [:]) == true)
        let archived = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: previous))
        #expect(archived["key"] == .string("newer"))
        try engine.uninstallPlugin(id)
        #expect(!FileManager.default.fileExists(atPath: previous.path))
    }

    @Test func version1161ConfigRulesAndStoredDataStillLoad() throws {
        let store = ConfigStore(directory: dir)
        let script = """
            function act(ctx, p) { ntfy.copy(ntfy.storage.get('label') + ': ' + p.suffix); }
            """
        _ = try writePackage(store.pluginsDirectory, id: id, permissions: ["storage", "clipboard.write"],
                                      script: script, providers: """
            [{"id":"\(id).act","kind":"action","name":"Act","description":"Act","function":"act",
              "params":[{"key":"suffix","label":"Suffix","kind":"text"}]}]
            """)
        let serverId = UUID()
        let topicId = UUID()
        let config = """
            {"schemaVersion":2,"servers":[{"id":"\(serverId)","url":"https://\(host)","auth":{"type":"token","token":"tk_fixture"}}],
             "topics":[{"id":"\(topicId)","serverId":"\(serverId)","topic":"\(topic)","label":"Example",
                        "alerts":{"3":{"show":"notification","timeoutSec":20}},"retention":{"count":500,"days":30}}],
             "plugins":{"grants":{"\(id)":{"permissions":["storage","clipboard.write"],"consented":["storage","clipboard.write"],"source":"installed"}},
                        "installedFrom":{"\(id)":"https://market.example/index.json"},"disabledIds":[],"localFolders":[]}}
            """
        let rules = """
            {"schemaVersion":1,"rules":[{"id":"\(UUID())","name":"Fixture","enabled":true,"topicIds":["\(topicId)"],"matchMode":"all",
               "conditions":[{"id":"\(UUID())","providerId":"builtin.titleContains","params":{"needle":"T"}}],
               "actions":[{"id":"\(UUID())","providerId":"\(id).act","params":{"suffix":"retained"}}],
               "skipTopicDefaults":true}]}
            """
        try Data(config.utf8).write(to: store.configURL)
        try Data(rules.utf8).write(to: store.rulesURL)
        try Data(#"{"lastEventTime":{"\#(serverId)":1700000000}}"#.utf8).write(to: store.stateURL)
        try FileManager.default.createDirectory(at: store.pluginDataDirectory, withIntermediateDirectories: true)
        try Data(#"{"label":"Existing"}"#.utf8).write(to: store.pluginDataDirectory.appendingPathComponent(id + ".json"))
        let m = makeMessage(topicId: topicId, id: "history")
        do {
            let history = try HistoryStore(url: store.historyURL)
            #expect(history.insert(m) == .inserted)
            history.delete(makeMessage(topicId: topicId, id: "deleted"))
        }
        do {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            try #require(sqlite3_open(store.historyURL.path, &db) == SQLITE_OK)
            try #require(sqlite3_exec(db, "ALTER TABLE deleted DROP COLUMN replay", nil, nil, nil) == SQLITE_OK)
        }

        let engine = try Engine(store: store, session: StubProtocol.session())
        let topic = try #require(engine.config.topic(topicId))
        #expect(engine.config.server(topic.serverId)?.auth == .token("tk_fixture"))
        #expect(engine.history.message(topicId: topicId, id: m.ntfy.id)?.raw == m.raw)
        #expect(engine.history.insert(makeMessage(topicId: topicId, id: "deleted")) == .duplicate)
        #expect(engine.store.loadState().lastEventTime[serverId.uuidString] == 1_700_000_000)
        #expect(engine.plugins.package(id)?.state == .active)
        var copied: String?
        engine.onCopy = { copied = $0 }
        #expect(engine.dispatcher.handle(m, config: engine.config, now: Date()).isEmpty)
        #expect(copied == "Existing: retained")
    }

    @Test func popupButtonClosesAfterItsPluginCameFromAnotherFolder() throws {
        let (engine, message, ref) = try popupEngine(script: "function onPopupAction(ctx) { ntfy.copy('button'); }")
        var copies: [String] = []
        engine.onCopy = { copies.append($0) }
        let other = try localPackage(engine, in: tempDir(), permissions: ["ui", "clipboard.write"],
                                     script: "function act(ctx) { return undefined; } function onPopupAction(ctx) { ntfy.copy('other'); }")
        try engine.consent(to: other)
        #expect(engine.pluginPopupAction(ref, buttonId: "action", topicId: message.topicId, messageId: message.ntfy.id) == .stale)
        #expect(copies.isEmpty)
    }

    @Test func dataWithoutAKnownOwnerIsNotHandedOver() throws {
        let engine = try engine()
        try FileManager.default.createDirectory(at: engine.pluginDataDirectory, withIntermediateDirectories: true)
        try Data(#"{"key":"old"}"#.utf8).write(to: PluginStorage.file(in: engine.pluginDataDirectory, pluginId: id))
        let package = try localPackage(engine, in: tempDir(), permissions: ["storage"], script: "function act(ctx) { return undefined; }")
        try engine.consent(to: package)
        #expect(PluginStorage(directory: engine.pluginDataDirectory, pluginId: id).get("key") == nil)
        #expect(FileManager.default.fileExists(atPath: PluginStorage.previousFile(in: engine.pluginDataDirectory, pluginId: id).path))
    }

    @Test func providerIDsStayWithAnAllowedPackageWhoseFolderIsGone() throws {
        let engine = try engine()
        let parent = "com.example.branch", child = parent + ".child"
        _ = try writePackage(engine.store.pluginsDirectory, id: parent, providers: """
            [{"id":"\(parent).act","kind":"action","name":"Act","description":"Act","function":"act"},
             {"id":"\(child).act","kind":"action","name":"Other","description":"Other","function":"act"}]
            """)
        try engine.update {
            $0.plugins.grants[parent] = PluginGrant(permissions: [], source: "installed")
            $0.plugins.grants[child] = PluginGrant(permissions: [], source: "local:/example/child")
        }
        engine.reloadPlugins()
        #expect(engine.plugins.package(parent)?.state == .active)
        #expect(engine.dispatcher.rules.registry.descriptors[child + ".act"] == nil)
    }

    private func popupEngine(script: String) throws -> (Engine, Message, PopupContent.PluginRef) {
        let engine = try engine()
        let package = try localPackage(engine, in: tempDir(), permissions: ["ui", "clipboard.write"],
                                       script: "function act(ctx) { return undefined; } " + script)
        try engine.consent(to: package)
        let topic = engine.config.topics[0]
        let raw = ntfyLine(id: "old", time: 1, topic: topic.topic)
        let wire = try JSONDecoder().decode(NtfyMessage.self, from: Data(raw.utf8))
        let message = Message(topicId: topic.id, ntfy: wire, receivedAt: Date(), isCatchUp: false, raw: raw)
        #expect(engine.history.insert(message) == .inserted)
        return (engine, message, PopupContent.PluginRef(pluginId: id, source: package.source.key, state: .null))
    }

    @Test func popupButtonClosesAfterTopicRename() throws {
        let (engine, message, ref) = try popupEngine(script: "function onPopupAction(ctx) { ntfy.copy('button'); }")
        var copies: [String] = []
        engine.onCopy = { copies.append($0) }
        try engine.update { $0.topics[0].topic = "ntfybar-renamed" }
        let result = engine.pluginPopupAction(ref, buttonId: "action", topicId: message.topicId, messageId: message.ntfy.id)
        #expect(result == .stale)
        #expect(copies.isEmpty)
    }

    @Test func failingPopupButtonKeepsItsMessageUnread() throws {
        let (engine, message, ref) = try popupEngine(script: "function onPopupAction(ctx) { throw new Error('Button failed'); }")
        let result = engine.pluginPopupAction(ref, buttonId: "action", topicId: message.topicId, messageId: message.ntfy.id)
        #expect(result == .failed)
        #expect(engine.history.message(topicId: message.topicId, id: message.ntfy.id)?.read == false)
    }
}

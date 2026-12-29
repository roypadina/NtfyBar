import Foundation
import Testing
@testable import NtfyBarCore

@Suite("Settings file decoding")
struct SettingsFileTests {
    @Test(arguments: [#"{"servers":{}}"#, #"{"servers":[{},false]}"#, #"{"topics":{}}"#, #"{"topics":[{},42]}"#])
    func configListsRejectWrongTypes(_ json: String) throws {
        let data = Data(json.utf8)
        #expect(throws: DecodingError.self) { try ConfigStore.decoder.decode(Config.self, from: data) }
        let store = ConfigStore(directory: tempDir())
        try data.write(to: store.configURL)
        _ = store.loadConfig()
        let files = try FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil)
        #expect(files.filter { $0.lastPathComponent.hasPrefix("config.corrupt-") }.compactMap { try? Data(contentsOf: $0) } == [data])
    }

    @Test(arguments: [#"{"rules":{}}"#, #"{"rules":[{},null]}"#])
    func rulesListRejectsWrongTypes(_ json: String) throws {
        let data = Data(json.utf8)
        #expect(throws: DecodingError.self) { try ConfigStore.decoder.decode(RulesFile.self, from: data) }
        let store = ConfigStore(directory: tempDir())
        try data.write(to: store.rulesURL)
        _ = store.loadRules()
        let files = try FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil)
        #expect(files.filter { $0.lastPathComponent.hasPrefix("rules.corrupt-") }.compactMap { try? Data(contentsOf: $0) } == [data])
    }

    @Test(arguments: ["{}", #"{"servers":null,"topics":null,"rules":null}"#, #"{"servers":[],"topics":[],"rules":[]}"#])
    func absentNullAndEmptyListsKeepTheirMeaning(_ json: String) throws {
        let data = Data(json.utf8)
        let config = try ConfigStore.decoder.decode(Config.self, from: data)
        #expect(config.servers.count == (json.contains("[]") ? 0 : 1))
        #expect(config.topics.isEmpty)
        #expect(try ConfigStore.decoder.decode(RulesFile.self, from: data).rules.isEmpty)
    }

    @Test func ruleKeepsReadableTopicIDs() throws {
        let id = UUID()
        let json = #"{"topicIds":["wrong",42,"\#(id.uuidString)",null,{}]}"#
        let rule = try ConfigStore.decoder.decode(Rule.self, from: Data(json.utf8))
        #expect(rule.topicIds == [id])
        #expect(rule.enabled)
    }

    @Test(arguments: ["null", "{}", #""any""#, #"["wrong",null,42]"#])
    func ruleWithUnreadableTopicScopeIsOff(_ scope: String) throws {
        let rule = try ConfigStore.decoder.decode(Rule.self, from: Data(#"{"topicIds":\#(scope)}"#.utf8))
        #expect(rule.topicIds == [Rule.noTopic])
        #expect(!rule.enabled)
    }

    @Test(arguments: ["{}", #"{"topicIds":[]}"#])
    func ruleWithEveryTopicStaysOn(_ json: String) throws {
        let rule = try ConfigStore.decoder.decode(Rule.self, from: Data(json.utf8))
        #expect(rule.topicIds.isEmpty)
        #expect(rule.enabled)
    }

    @Test @MainActor func version1161FilesKeepSettingsHistoryAndPluginData() throws {
        let store = ConfigStore(directory: tempDir())
        let serverId = UUID(), publicId = UUID(), topicId = UUID(), ruleId = UUID(), stepId = UUID()
        let pluginId = "com.example.legacy"
        let config = """
        {"schemaVersion":2,
         "servers":[{"id":"\(serverId)","url":"https://settings.example/path","auth":{"type":"token","token":"tk_legacy"}},
                    {"id":"\(publicId)","url":"https://public.example","auth":{"type":"none"}}],
         "topics":[{"id":"\(topicId)","serverId":"\(serverId)","topic":"ntfybar-legacy-example","label":"Example",
                    "alerts":{"5":{"show":"both","timeoutSec":0}},"popup":{"position":"topRight"},"inPanel":false}],
         "plugins":{"grants":{"\(pluginId)":{"permissions":["storage"],"consented":["storage"],"source":"installed"}},
                    "marketplaces":["https://market.example/plugins.json"],"installedFrom":{"\(pluginId)":"https://market.example/plugins.json"}},
         "extra":{"keep":true}}
        """
        let rules = """
        {"schemaVersion":1,"rules":[{"id":"\(ruleId)","name":"Example","enabled":true,"topicIds":["\(topicId)"],
                                     "conditions":[{"id":"\(stepId)","providerId":"builtin.hasClick","params":{}}]}]}
        """
        let state = """
        {"lastEventTime":{"\(serverId)":1700000000},"supportPrompt":{"delivered":7}}
        """
        try Data(config.utf8).write(to: store.configURL)
        try Data(rules.utf8).write(to: store.rulesURL)
        try Data(state.utf8).write(to: store.stateURL)
        _ = try writePackage(store.pluginsDirectory, id: pluginId, permissions: ["storage"],
                             script: "function check(ctx) { return ntfy.storage.get('example') === 'kept'; }", providers: """
            [{"id":"\(pluginId).check","kind":"condition","name":"Check","description":"Read example data.","function":"check"}]
            """)
        try FileManager.default.createDirectory(at: store.pluginDataDirectory, withIntermediateDirectories: true)
        let pluginData = Data(#"{"example":"kept"}"#.utf8)
        let pluginDataURL = store.pluginDataDirectory.appendingPathComponent("\(pluginId).json")
        try pluginData.write(to: pluginDataURL)
        let history = try HistoryStore(url: store.historyURL)
        _ = history.insert(makeMessage(topicId: topicId, id: "saved-example"))
        history.close()

        let engine = try Engine(store: store, session: StubProtocol.session())
        defer { engine.stop() }
        #expect(engine.config.servers.map(\.id) == [serverId, publicId])
        #expect(engine.config.servers.first?.authorizationHeader() == "Bearer tk_legacy")
        #expect(engine.config.topic(topicId)?.band(5).show == .both)
        #expect(engine.config.topic(topicId)?.popup.position == .topRight)
        #expect(engine.config.topic(topicId)?.inPanel == false)
        #expect(engine.rules.rules.first?.id == ruleId)
        #expect(engine.rules.rules.first?.topicIds == [topicId])
        #expect(engine.rules.rules.first?.conditions.first?.id == stepId)
        #expect(engine.history.recent(topicId: topicId, limit: 1).map(\.ntfy.id) == ["saved-example"])
        #expect(store.loadState().lastEventTime[serverId.uuidString] == 1_700_000_000)
        #expect(engine.config.plugins.grants[pluginId]?.permissions == ["storage"])
        #expect(engine.pluginPackages.first?.state == .active)
        #expect(try Data(contentsOf: pluginDataURL) == pluginData)
        let topic = try #require(engine.config.topic(topicId))
        let ctx = ProviderContext(message: makeMessage(topicId: topicId), topic: topic, config: engine.config)
        #expect(try engine.dispatcher.rules.registry.evaluate("\(pluginId).check", ctx, [:]))
        #expect(try Data(contentsOf: store.rulesURL) == Data(rules.utf8))

        let bound = try String(contentsOf: store.configURL, encoding: .utf8)
        #expect(bound.contains("extra"))
        let edited = bound.replacingOccurrences(of: "https://settings.example/path", with: "https://other.example/path")
        try Data(edited.utf8).write(to: store.configURL)
        engine.reloadIfChangedOnDisk()
        #expect(engine.config.server(serverId)?.url == "https://other.example/path")
        #expect(engine.config.server(serverId)?.authorizationHeader() == nil)
        #expect(engine.config.server(serverId)?.needsSignIn == true)

        let reopened = try Engine(store: store, session: StubProtocol.session())
        defer { reopened.stop() }
        #expect(reopened.config.server(serverId)?.loginFor == "https://settings.example:443")
        #expect(reopened.config.server(serverId)?.authorizationHeader() == nil)
    }

    /// A script may write back only the fields it knows.
    @MainActor @Test func aLoginStaysWithItsAddressWhenAFileComesBackWithoutLoginFor() throws {
        let store = ConfigStore(directory: tempDir()), id = UUID()
        func write(_ url: String, _ token: String) throws {
            try Data(#"{"schemaVersion":2,"servers":[{"id":"\#(id)","url":"\#(url)","auth":{"type":"token","token":"\#(token)"}}]}"#.utf8).write(to: store.configURL)
        }
        try store.ensureDirectory()
        try write("https://settings.example", "tk_example")
        let engine = try Engine(store: store, session: StubProtocol.session())
        defer { engine.stop() }
        #expect(engine.config.servers[0].authorizationHeader() == "Bearer tk_example")
        try write("https://other.example", "tk_example")
        engine.reloadIfChangedOnDisk()
        #expect(engine.config.servers[0].needsSignIn)

        try write("https://other.example", "tk_example")
        let reopened = try Engine(store: store, session: StubProtocol.session())
        defer { reopened.stop() }
        #expect(reopened.config.servers[0].needsSignIn)
        try write("https://settings.example", "tk_example")
        reopened.reloadIfChangedOnDisk()
        #expect(reopened.config.servers[0].authorizationHeader() == "Bearer tk_example")
        try write("https://other.example", "tk_new")
        reopened.reloadIfChangedOnDisk()
        #expect(reopened.config.servers[0].authorizationHeader() == "Bearer tk_new", "a new login belongs to the address it came with")
    }

    @MainActor @Test(arguments: [#""servers":[]"#, #""servers":[{"id":"ID","url":"https://settings.example"}]"#,
                                 #""servers":[{"id":"ID","url":"https://settings.example","auth":{"type":"token","token":"tk_example"},"loginFor":null}]"#])
    func aLoginStaysWithItsAddressAcrossAFileInBetween(between: String) throws {
        let store = ConfigStore(directory: tempDir()), id = UUID().uuidString
        func write(_ servers: String) throws { try Data(#"{"schemaVersion":2,\#(servers)}"#.replacingOccurrences(of: "ID", with: id).utf8).write(to: store.configURL) }
        func server(_ url: String) -> String { #""servers":[{"id":"ID","url":"\#(url)","auth":{"type":"token","token":"tk_example"}}]"# }
        try store.ensureDirectory()
        try write(server("https://settings.example"))
        let engine = try Engine(store: store, session: StubProtocol.session())
        defer { engine.stop() }
        try write(between)
        engine.reloadIfChangedOnDisk()
        try engine.update { $0.publish.title = "Example" }
        try write(server("https://other.example"))
        engine.reloadIfChangedOnDisk()
        #expect(engine.config.servers[0].needsSignIn)

        try engine.update { $0.servers = [] }
        #expect(store.loadState().logins.isEmpty, "a server removed in Settings leaves nothing behind")
    }

    @MainActor @Test func aLinkedConfigFileStaysALink() throws {
        let store = ConfigStore(directory: tempDir()), target = tempDir().appendingPathComponent("config.json")
        try store.ensureDirectory()
        try ConfigStore.encoder.encode(Config()).write(to: target)
        try FileManager.default.createSymbolicLink(at: store.configURL, withDestinationURL: target)
        var changed = Config()
        changed.publish.title = "Linked"
        try store.saveConfig(changed)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: store.configURL.path)) == target.path)
        #expect(try ConfigStore.decoder.decode(Config.self, from: Data(contentsOf: target)).publish.title == "Linked")
    }

    @MainActor @Test func aTopicThatCannotBeRemovedKeepsItsHistoryAndRules() throws {
        let topicId = UUID()
        let (engine, _) = try makeQAEngine(dir: tempDir(), host: uniqueHost(), topic: "ntfybar-tests", topicId: topicId)
        defer { engine.stop() }
        try engine.updateRules { $0 = [Rule(name: "Example", topicIds: [topicId])] }
        engine.history.insert(makeMessage(topicId: topicId))
        try FileManager.default.removeItem(at: engine.store.configURL)
        try FileManager.default.createDirectory(at: engine.store.configURL, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try engine.removeTopic(topicId) }
        #expect(engine.config.topic(topicId) != nil)
        #expect(engine.history.count() == 1)
        #expect(engine.rules.rules[0].enabled)
        try FileManager.default.removeItem(at: engine.store.configURL)
        try engine.removeTopic(topicId)
        #expect(engine.config.topics.isEmpty && engine.history.count() == 0 && !engine.rules.rules[0].enabled)
    }
}

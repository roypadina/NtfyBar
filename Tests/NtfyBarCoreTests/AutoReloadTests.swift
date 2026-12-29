import Foundation
import Testing
@testable import NtfyBarCore

/// Edits to config.json / rules.json made outside the app apply without a restart.
@Suite("Auto reload")
@MainActor
struct AutoReloadTests {
    @Test func appEditsIncludeFilesChangedBeforeTheFirstPoll() throws {
        let store = ConfigStore(directory: tempDir())
        var config = Config()
        config.servers = [ServerConfig(url: "https://settings.example")]
        try store.saveConfig(config)
        let rule = Rule(name: "Original")
        try store.saveRules(RulesFile(rules: [rule]))
        let engine = try Engine(store: store, session: StubProtocol.session())
        defer { engine.stop() }

        config.topics = [TopicConfig(serverId: config.servers[0].id, topic: "example", label: "File edit")]
        try store.saveConfig(config)
        engine.startWatchingFiles(interval: 3600)
        try engine.update { $0.quietHours.maxPriority = 3 }
        #expect(store.loadConfig().topics.map(\.label) == ["File edit"])
        #expect(store.loadConfig().quietHours.maxPriority == 3)

        var external = RulesFile(rules: [rule])
        external.rules[0].name = "File edit"
        try store.saveRules(external)
        try engine.updateRules { $0[0].enabled = false }
        #expect(store.loadRules().rules.first?.name == "File edit")
        #expect(store.loadRules().rules.first?.enabled == false)
    }

    @Test func savesCopyAsideUnreadableFilesEvenAfterAPoll() throws {
        let store = ConfigStore(directory: tempDir())
        try store.saveConfig(Config())
        try store.saveRules(RulesFile(rules: [Rule(name: "Original")]))
        let engine = try Engine(store: store, session: StubProtocol.session())
        defer { engine.stop() }

        let brokenConfig = Data("{\"topics\":[".utf8), brokenRules = Data("{\"rules\":[".utf8)
        try brokenConfig.write(to: store.configURL)
        try brokenRules.write(to: store.rulesURL)
        engine.reloadIfChangedOnDisk()
        try engine.update { $0.quietHours.maxPriority = 3 }
        try engine.updateRules { $0[0].name = "Saved" }

        let files = try FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil)
        #expect(files.filter { $0.lastPathComponent.hasPrefix("config.corrupt-") }.compactMap { try? Data(contentsOf: $0) } == [brokenConfig])
        #expect(files.filter { $0.lastPathComponent.hasPrefix("rules.corrupt-") }.compactMap { try? Data(contentsOf: $0) } == [brokenRules])
        #expect(store.loadConfig().quietHours.maxPriority == 3)
        #expect(store.loadRules().rules.first?.name == "Saved")
    }

    @Test func reloadFilesKeepsRunningSettingsAndLeavesUnreadableFilesInPlace() throws {
        let store = ConfigStore(directory: tempDir())
        var config = Config()
        config.quietHours.maxPriority = 2
        let rules = RulesFile(rules: [Rule(name: "Original")])
        try store.saveConfig(config)
        try store.saveRules(rules)
        let engine = try Engine(store: store, session: StubProtocol.session())
        defer { engine.stop() }

        let broken = Data("{".utf8)
        try broken.write(to: store.configURL)
        try broken.write(to: store.rulesURL)
        engine.reloadFromDisk()
        #expect(engine.config == config)
        #expect(engine.rules == rules)
        #expect(engine.dispatcher.rules.rules == rules.rules)
        #expect((try? Data(contentsOf: store.configURL)) == broken)
        #expect((try? Data(contentsOf: store.rulesURL)) == broken)
    }

    @Test func fileChangedDuringSaveIsStillAvailableToReload() throws {
        let store = ConfigStore(directory: tempDir())
        try store.saveConfig(Config())
        let engine = try Engine(store: store, session: StubProtocol.session())
        defer { engine.stop() }
        var external = engine.config
        external.launchAtLogin = false

        #expect(throws: CocoaError.self) {
            try engine.update { config in
                try store.saveConfig(external)
                config.quietHours.maxPriority = 2
            }
        }
        engine.reloadIfChangedOnDisk()
        #expect(engine.config == external)
        #expect(store.loadConfig() == external)
    }

    @Test func externalEditsApplyAndBrokenFilesAreIgnored() throws {
        let store = ConfigStore(directory: tempDir())
        try store.saveConfig(Config())
        let e = try Engine(store: store, session: StubProtocol.session())
        e.startWatchingFiles(interval: 3600)  // poll by hand below
        defer { e.stop() }

        // Our own save is not mistaken for an outside change.
        try e.update { $0.quietHours.maxPriority = 3 }
        e.reloadIfChangedOnDisk()
        #expect(e.config.quietHours.maxPriority == 3)

        // An agent adds a topic by rewriting the file.
        var c = e.config
        c.topics.append(TopicConfig(serverId: c.servers[0].id, topic: "ntfybar-9f3a1c7b2e", label: "Added by an agent"))
        try store.saveConfig(c)
        e.reloadIfChangedOnDisk()
        #expect(e.config.topics.map(\.label) == ["Added by an agent"])

        // Half-written file: ignored, settings kept, file left where it is.
        try Data("{ \"topics\": [".utf8).write(to: store.configURL)
        e.reloadIfChangedOnDisk()
        #expect(e.config.topics.count == 1)
        #expect(FileManager.default.fileExists(atPath: store.configURL.path))

        // Rules too.
        try store.saveRules(RulesFile(rules: [Rule(name: "From the file", conditions: [RuleStep("builtin.hasClick")])]))
        e.reloadIfChangedOnDisk()
        #expect(e.rules.rules.map(\.name) == ["From the file"])
        #expect(e.dispatcher.rules.rules.map(\.name) == ["From the file"])
    }
}

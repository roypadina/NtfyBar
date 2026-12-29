import Foundation
import XCTest
@testable import NtfyBarCore

private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func launch(_ tool: String, _ arguments: [String]) throws -> (code: Int32, output: String) {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = arguments
    (p.standardOutput, p.standardError) = (pipe, pipe)
    try p.run()
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    return (p.terminationStatus, out)
}

/// The languages the app ships, compiled as Scripts/package_app.sh does it.
final class CatalogTests: XCTestCase {
    /// Red for a new text without a translation, or a readable text that nobody made translatable.
    func testEveryTextIsTranslated() throws {
        let (code, output) = try launch("/usr/bin/python3", [repo.appendingPathComponent("Scripts/l10n.py").path, "--quick"])
        XCTAssertEqual(code, 0, output)
    }

    /// The made-up profile below, used in Chinese, English and Chinese again: nothing stored, sent to a command or given to a plugin changes.
    @MainActor
    func testSwitchingTheLanguageBackAndForthChangesNoData() throws {
        let languages = tempDir(), profile = tempDir()
        defer { for d in [languages, profile] { try? FileManager.default.removeItem(at: d) } }
        for name in ["Localizable", "BundledPlugins"] {
            let (code, output) = try launch("/usr/bin/xcrun", ["xcstringstool", "compile", repo.appendingPathComponent("Resources/\(name).xcstrings").path, "-o", languages.path])
            XCTAssertEqual(code, 0, output)
        }
        let chinese = try XCTUnwrap(Bundle(url: languages.appendingPathComponent("zh-Hans.lproj")))

        let store = ConfigStore(directory: profile)
        try makeProfile(store)
        let first = try use(store)
        for language in [chinese, nil, chinese, nil] {
            let now = try language.map { try withLanguage($0) { try use(store) } } ?? use(store)
            XCTAssertEqual(now.files, first.files)
            XCTAssertEqual(now.effects, first.effects)
            XCTAssertEqual(now.label, first.label)
            XCTAssertEqual(now.history, first.history)
            XCTAssertEqual(now.shown == first.shown, language == nil, "the shown names do follow the language")
        }
    }

    @MainActor
    private func makeProfile(_ store: ConfigStore) throws {
        let server = ServerConfig(url: "https://qa.invalid")
        var named = TopicConfig(serverId: server.id, topic: "made-up-1", label: "Home")
        named.alerts = TopicConfig.defaultAlerts.mapValues { _ in AlertBand(show: .both, timeoutSec: 20, sound: "Basso") }
        named.command = CommandSettings(command: "true")
        named.copyLatestHotkey = "ctrl+opt+cmd+space"
        var unnamed = TopicConfig(serverId: server.id, topic: "made-up-2", label: "")
        unnamed.command = CommandSettings(command: "true")
        unnamed.popup.card = PluginCard(providerId: "com.ntfybar.alert-card.show", params: ["position": .string("topRight"), "level": .string("floating")])
        unnamed.alerts = TopicConfig.defaultAlerts.mapValues { _ in AlertBand(show: .popup) }
        var config = Config()
        (config.servers, config.topics) = ([server], [named, unnamed])
        try store.saveConfig(config)
        let registry = ProviderRegistry()
        func step(_ d: ProviderDescriptor) -> RuleStep { RuleStep(d.id, Dictionary(uniqueKeysWithValues: d.params.compactMap { p in p.choices?.last.map { (p.key, .string($0)) } })) }
        try store.saveRules(RulesFile(rules: [
            Rule(name: "New rule", topicIds: [named.id], conditions: registry.catalog(.condition).map(step), actions: registry.catalog(.action).map(step)),
            Rule(name: "Untitled rule", actions: [RuleStep("builtin.copy", ["what": .string("title")])]),
        ]))
        let history = try HistoryStore(url: store.historyURL)
        for (i, topic) in [named, unnamed].enumerated() { history.insert(makeMessage(topicId: topic.id, id: "m\(i)", title: "Untitled topic", body: "Copy")) }
    }

    /// Starts the app's engine on the profile, uses and saves everything once, and says what is stored and what a message does.
    @MainActor
    private func use(_ store: ConfigStore) throws -> (files: [String: String], effects: [String], label: [String], history: [String], shown: [String]) {
        let engine = try Engine(store: store, bundledPlugins: bundledPluginsDir, appVersion: "9.9.9")
        for package in engine.plugins.packages where package.manifest != nil { try engine.consent(to: package) }
        for i in engine.config.topics.indices {
            try engine.update { $0.topics[i].enabled.toggle() }
            try engine.update { $0.topics[i].enabled.toggle() }
        }
        try engine.updateRules { rules in for i in rules.indices { rules[i].enabled.toggle() } }
        try engine.updateRules { rules in for i in rules.indices { rules[i].enabled.toggle() } }
        engine.reloadPlugins()
        engine.reloadFromDisk()

        var effects: [String] = []
        for topic in engine.config.topics {
            let m = makeMessage(topicId: topic.id, id: "live", title: "Disk", receivedAt: Date(timeIntervalSince1970: 1_700_000_000))
            for case let .runCommand(settings, message, label, _) in engine.dispatcher.plan(m, topic: topic, config: engine.config) {
                effects.append("\(settings.command) \(message.ntfy.id) \(label) \(CommandRunner.environment(for: message, topic: topic)["NTFY_TOPIC_LABEL"] ?? "-")")
            }
        }
        let files = try [store.configURL, store.rulesURL].map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)) }
        return (Dictionary(uniqueKeysWithValues: files), effects, engine.config.topics.map(\.displayLabel),
                engine.history.recent(limit: 10).map { "\($0.id) \($0.title ?? "") \($0.body)" },
                engine.config.topics.map(\.localizedLabel) + engine.rules.rules.map(\.shownName))
    }
}

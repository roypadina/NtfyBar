import Foundation
import XCTest
@testable import NtfyBarCore

final class LanguagePluginTests: XCTestCase {
    @MainActor
    func testBundledCardChoicePersistsInRulesAndTopicPlans() throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(directory: directory)
        let engine = try Engine(store: store, bundledPlugins: bundledPluginsDir, appVersion: "1.16.2")
        let package = try XCTUnwrap(engine.plugins.package("com.ntfybar.alert-card"))
        try engine.consent(to: package)
        let manifest = try XCTUnwrap(package.manifest)
        let provider = try XCTUnwrap(engine.dispatcher.rules.registry.descriptors[manifest.providers[0].id])
        let spec = try XCTUnwrap(provider.params.first { $0.key == "position" })
        let choice = try XCTUnwrap(spec.choices?.last)
        let params: Params = [spec.key: .string(choice)]
        let server = ServerConfig(url: "https://example.invalid")
        var topic = TopicConfig(serverId: server.id, topic: "fake-topic", label: "Example")
        topic.popup.card = PluginCard(providerId: provider.id, params: params)
        topic.alerts["3"] = AlertBand(show: .popup)
        let rule = Rule(name: "Example rule", actions: [RuleStep(provider.id, params)])
        try engine.update { $0.servers = [server]; $0.topics = [topic] }
        try engine.updateRules { $0 = [rule] }
        let englishConfig = store.loadConfig()
        let englishRules = store.loadRules()

        let language = directory.appendingPathComponent("zh-Hans.lproj")
        try FileManager.default.createDirectory(at: language, withIntermediateDirectories: true)
        let strings = ["Alert Card": "警报卡", "Show alert card": "显示警报卡", "Position": "位置", "topRight": "右上角"]
        try PropertyListSerialization.data(fromPropertyList: strings, format: .binary, options: 0)
            .write(to: language.appendingPathComponent("BundledPlugins.strings"))

        try withLanguage(["Alert Card": "Wrong table"]) {
            XCTAssertEqual(localizedPlugin("Alert Card"), "Alert Card")
        }
        try withLanguage(try XCTUnwrap(Bundle(url: language))) {
            XCTAssertEqual(localizedPlugin(manifest.name), "警报卡")
            XCTAssertEqual(provider.shownName, "显示警报卡")
            XCTAssertEqual(spec.shownLabel(plugin: true), "位置")
            XCTAssertEqual(spec.shownChoice(choice, plugin: true), "右上角")
            XCTAssertEqual(engine.pluginName(manifest.id), "警报卡")
            engine.reloadPlugins()
            XCTAssertEqual(spec.choices, ["topCenter", "topRight"])

            try engine.update { $0.topics[0].popup.card?.params[spec.key] = .string(choice) }
            try engine.updateRules { $0[0].actions[0].params[spec.key] = .string(choice) }
            XCTAssertEqual(store.loadConfig(), englishConfig)
            XCTAssertEqual(store.loadRules(), englishRules)

            let context = ProviderContext(message: makeMessage(topicId: topic.id), topic: topic, config: engine.config)
            let effects = try engine.dispatcher.rules.registry.run(provider.id, context, params).effects
            guard case let .pluginPopup(request)? = effects.first else { return XCTFail("No plugin popup") }
            XCTAssertEqual(request.pluginName, "警报卡")
            XCTAssertEqual(request.content.header, "Example · 警报卡")
            XCTAssertEqual(request.spec.position, .topRight)
        }
    }

    @MainActor
    func testBuiltinPresentationKeepsRawChoices() throws {
        try withLanguage(["Copy to clipboard": "复制到剪贴板", "What": "内容", "title": "标题", "Open dashboard": "打开面板"]) {
            let registry = ProviderRegistry()
            let provider = try XCTUnwrap(registry.descriptors["builtin.copy"])
            let spec = try XCTUnwrap(provider.params.first)
            XCTAssertEqual(provider.id, "builtin.copy")
            XCTAssertEqual(provider.shownName, "复制到剪贴板")
            XCTAssertEqual(spec.key, "what")
            XCTAssertEqual(spec.shownLabel(plugin: false), "内容")
            XCTAssertEqual(spec.choices, ["message", "title", "click", "json", "template"])
            XCTAssertEqual(spec.shownChoice("title", plugin: false), "标题")
            let popup = registry.descriptors["builtin.popup"]?.params.first { $0.key == "buttonLabel" }
            XCTAssertEqual(popup?.shownPlaceholder(plugin: false), "打开面板")
        }
    }

    @MainActor
    func testInstallConflictAndPermissionUseRawIdentifiers() throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try Engine(store: ConfigStore(directory: directory), bundledPlugins: bundledPluginsDir, appVersion: "1.16.2")
        let id = "com.ntfybar.alert-card"
        let source = PluginSettings.officialMarketplace
        let manifest = try XCTUnwrap(engine.plugins.package(id)?.manifest)
        XCTAssertEqual(engine.installConflict(id: id, marketplaceURL: source), "Bundled with NtfyBar")
        try withLanguage(["Bundled with NtfyBar": "随 NtfyBar 提供", "invalid package: %@": "插件包无效：%@", "missing file: %@": "缺少文件：%@", "ui": "界面"]) {
            XCTAssertEqual(engine.installConflict(id: id, marketplaceURL: source), "随 NtfyBar 提供")
            XCTAssertEqual(Permission.ui.label, "界面")
            XCTAssertEqual(Permission(rawValue: "ui"), .ui)
            let errors = manifest.packageErrors(folderName: id, fileSizes: ["plugin.json": 1], appVersion: "1.16.2")
            XCTAssertEqual(errors, ["缺少文件：main.js"])
            XCTAssertEqual(MarketplaceError.invalidPackage(errors).description, "插件包无效：缺少文件：main.js")
        }
    }
}

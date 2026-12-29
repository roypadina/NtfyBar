import Foundation
import NtfyBarCore
import XCTest
@testable import NtfyBarApp

final class LanguageSettingsTests: XCTestCase {
    @MainActor
    func testPaneTitleAndStoredValueAreSeparate() throws {
        let rawValue = SettingsPane.topics.rawValue
        try withLanguage(["Topics": "主题"]) {
            XCTAssertEqual(SettingsPane.topics.label, "主题")
            XCTAssertEqual(SettingsPane(rawValue: rawValue), .topics)
            XCTAssertEqual(rawValue, "topics")
        }
        XCTAssertEqual(SettingsPane(rawValue: rawValue)?.label, "Topics")
    }

    @MainActor
    func testDefaultRuleNamesAreDisplayOnlyUntilEdited() throws {
        let legacy = try ConfigStore.decoder.decode(Rule.self, from: Data("{}".utf8))
        let new = Rule(name: "New rule")
        let draft = RuleEdit(new)
        try withLanguage(["New rule": "新规则", "Untitled rule": "未命名规则", "Mine": "我的"]) {
            XCTAssertEqual(legacy.name, "Untitled rule")
            XCTAssertEqual(legacy.shownName, "未命名规则")
            XCTAssertEqual(draft.shownName, "新规则")
            XCTAssertTrue(draft.isClean)
            let saved = try ConfigStore.decoder.decode(Rule.self, from: ConfigStore.encoder.encode(draft.draft))
            XCTAssertEqual(saved.name, "New rule")
            draft.shownName = "Mine"
            XCTAssertEqual(draft.draft.name, "Mine")
            XCTAssertEqual(draft.shownName, "Mine")
        }
        XCTAssertEqual(legacy.shownName, "Untitled rule")
    }

    @MainActor
    func testInstallStateDoesNotUseTheLabel() throws {
        try withLanguage(["Installed": "相同", "Install…": "相同", "Update…": "相同"]) {
            XCTAssertNil(PluginsTab.installLabel(available: "1.0.0", installed: "1.0.0"))
            XCTAssertEqual(PluginsTab.installLabel(available: "1.0.0", installed: nil), "相同")
            XCTAssertEqual(PluginsTab.installLabel(available: "1.0.0", installed: "0.9.0"), "相同")
        }
    }

    func testPriorityAndShortcutDataStayStable() throws {
        try withLanguage(["priority.default": "普通", "Add a command to run.": "添加命令"]) {
            XCTAssertEqual(PopupContent.priorityInfo(3).word, "普通")
            var topic = TopicConfig(serverId: UUID(), topic: "example", label: "Example")
            topic.runLatestHotkey = "ctrl+cmd+K"
            var config = Config()
            config.topics = [topic]
            let plan = HotkeyPlan(config: config)
            let slot = HotkeySlot(topicId: topic.id, action: .runLatest)
            XCTAssertEqual(plan.problems[slot], "添加命令")
            XCTAssertEqual(topic.hotkey(.runLatest), "ctrl+cmd+K")
        }
    }
}

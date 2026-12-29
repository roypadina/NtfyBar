import XCTest
@testable import NtfyBarCore

final class LanguageCoreTests: XCTestCase {
    @MainActor
    func testUnnamedTopicDisplayKeepsCommandAndRuleLabel() async throws {
        var topic = TopicConfig(serverId: UUID(), topic: "example", label: "")
        let message = Message(topicId: topic.id, ntfy: NtfyMessage(id: "one", time: 0, topic: "example", message: "Body"),
                              receivedAt: Date(timeIntervalSince1970: 0), isCatchUp: false, raw: "{}")
        topic.alerts["3"] = AlertBand(show: .both)
        topic.command = CommandSettings(command: "exit 0")
        let encoded = try JSONEncoder().encode(topic)
        try withLanguage(["Untitled topic": "无标题主题"]) {
            XCTAssertEqual(topic.localizedLabel, "无标题主题")
            XCTAssertEqual(topic.displayLabel, "Untitled topic")
            XCTAssertEqual(CommandRunner.environment(for: message, topic: topic)["NTFY_TOPIC_LABEL"], "Untitled topic")
            XCTAssertEqual(try JSONDecoder().decode(TopicConfig.self, from: encoded).label, "")
            let effects = Dispatcher().plan(message, topic: topic, config: Config())
            XCTAssertEqual(effects.compactMap { if case let .notify(_, label) = $0 { label } else { nil } }, ["无标题主题"])
            XCTAssertEqual(effects.compactMap { if case let .popup(request) = $0 { request.label } else { nil } }, ["无标题主题"])
            XCTAssertEqual(effects.compactMap { if case let .runCommand(_, _, label, _) = $0 { label } else { nil } }, ["Untitled topic"])
            topic.label = "Untitled topic"
            XCTAssertEqual(topic.localizedLabel, "Untitled topic")
        }
    }

    func testShortcutTextAndProblemLocalization() throws {
        let hotkey = try XCTUnwrap(Hotkey("command+Space"))
        var config = Config()
        var topic = TopicConfig(serverId: UUID(), topic: "example", label: "")
        topic.copyLatestHotkey = hotkey.text
        topic.sendClipboardHotkey = hotkey.text
        config.topics = [topic]
        let slot = HotkeySlot(topicId: topic.id, action: .sendClipboard)
        try withLanguage(["Space": "空格", "Untitled topic": "无标题主题",
                          "Copy latest message": "复制最新消息",
                          "%@ is already used for %@ in %@.": "%3$@ 已使用 %1$@（%2$@）"]) {
            XCTAssertEqual(hotkey.symbols, "⌘空格")
            XCTAssertEqual(hotkey.text, "cmd+space")
            XCTAssertEqual(Hotkey(hotkey.text), hotkey)
            XCTAssertNil(Hotkey("cmd+空格"))
            XCTAssertEqual(HotkeyPlan(config: config).problems[slot], "无标题主题 已使用 ⌘空格（复制最新消息）")
            XCTAssertEqual(HotkeyAction.sendClipboard.rawValue, "sendClipboard")
        }
        XCTAssertEqual(hotkey.symbols, "⌘Space")
    }

    func testConnectionProblemKeepsItsStateWhenTextChanges() throws {
        var config = Config()
        let topic = TopicConfig(serverId: config.servers[0].id, topic: "example", label: "Example")
        config.topics = [topic]
        config.pausedUntil = .distantFuture
        try withLanguage(["Sign-in failed — check Settings › Servers": "登录失败", "Paused until resumed": "已暂停"]) {
            let states: [UUID: NtfyStream.State] = [topic.id: .authFailed(status: 401)]
            let connection = StatusSummary.connection(config: config, states: states)
            XCTAssertEqual(connection.problem, .settings)
            XCTAssertEqual(connection.text, "登录失败")
            XCTAssertEqual(StatusSummary.line(config: config, states: states, now: Date()), "已暂停 · 登录失败")
        }
    }

    func testPublishReasonAndOutgoingActionKeepEnglishData() throws {
        let error = PublishError.partial(sent: 2, of: 3, cause: .http(403))
        try withLanguage(["not allowed on this topic": "无法发送到此主题",
                          "sent %lld of %lld, then %@": "已发送 %1$lld/%2$lld，%3$@",
                          "Copy": "复制"]) {
            XCTAssertEqual(error.reason, "已发送 2/3，无法发送到此主题")
            let request = PublishRequest(topicId: UUID(), message: "keep this", copyButton: true)
            let body = Publisher.body(request, topic: "example", priority: 3)
            XCTAssertEqual(body["actions"] as? [[String: String]], [["action": "copy", "label": "Copy", "value": "keep this"]])
        }
    }

    func testPopupTitleAndCopyAction() throws {
        let topic = TopicConfig(serverId: UUID(), topic: "example", label: "")
        func popup(title: String?) -> PopupContent {
            let m = Message(topicId: topic.id, ntfy: NtfyMessage(id: "one", time: 0, topic: "example", title: title, message: "Copy"),
                            receivedAt: Date(timeIntervalSince1970: 0), isCatchUp: false, raw: "{}")
            return PopupContent.forMessage(PopupRequest(message: m, label: topic.localizedLabel, settings: PopupSettings()))
        }
        try withLanguage(["Copy": "复制", "Untitled topic": "无标题主题", "priority.default": "默认优先级"]) {
            let untitled = popup(title: nil)
            XCTAssertEqual(untitled.title, "无标题主题")
            let copy = try XCTUnwrap(untitled.buttons.first { $0.id == "copy" })
            XCTAssertEqual(copy.label, "复制")
            XCTAssertEqual(copy.action, .copy("Copy"))
            XCTAssertEqual(PopupContent.priorityInfo(3).word, "默认优先级")
        }
    }
}

import XCTest
import NtfyBarCore
@testable import NtfyBarApp

@MainActor
final class LanguageWindowTests: XCTestCase {
    func testDayIdentitySurvivesCollidingTranslations() async throws {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let topicId = UUID()
        let messages = [now, now.addingTimeInterval(-86_400)].enumerated().map { index, date in
            Message(topicId: topicId, ntfy: NtfyMessage(id: String(index), time: Int64(date.timeIntervalSince1970), topic: "example"),
                    receivedAt: date, isCatchUp: false, raw: "{}")
        }
        let before = RecentList.days(messages, now: now)
        try withLanguage(["Today": "同一天", "Yesterday": "同一天"]) {
            let days = RecentList.days(messages, now: now)
            XCTAssertEqual(days.map(\.title), ["同一天", "同一天"])
            XCTAssertEqual(days.map(\.id), before.map(\.id))
            XCTAssertNotEqual(days[0].id, days[1].id)
        }
    }

    func testFilterSentenceReordersUntranslatedTopicAndQuery() async throws {
        let filter = HistoryFilter(unreadOnly: true, text: "Copy")
        try withLanguage(["unread messages from %@ with “%@”": "“%2$@” · %1$@", "Copy": "复制", "Home": "家"]) {
            XCTAssertEqual(RecentList.words(filter, topic: "Home"), "“Copy” · Home")
        }
    }

    func testMigrationCountsOriginalNoteData() async throws {
        try withLanguage(["NtfyBar 1.4: 1 rule became topic plans": "已迁移一条规则",
                          "absorbed rule": "迁移规则"]) {
            let note = AppModel.migrationNotice(["absorbed rule 'Example' into Example", "迁移规则", "left alone"])
            XCTAssertEqual(note?.title, "已迁移一条规则")
        }
    }

    func testPopupFixtureIdentityAndCopyControl() async throws {
        let original = PopupFixtures.content(.low)
        try withLanguage(["Backups": "备份", "Backup finished": "备份", "Copy": "复制"]) {
            let translated = PopupFixtures.content(.low)
            XCTAssertEqual(translated.header, "备份")
            XCTAssertEqual(translated.title, "备份")
            XCTAssertEqual(translated.key, original.key)
            XCTAssertEqual(translated.messageId, original.messageId)
            XCTAssertEqual(translated.date, original.date)
            let state = PopupState(translated)
            let card = PopupView(state: state).card(state)
            XCTAssertTrue(card.titleRepeatsMeta)
            XCTAssertEqual(card.group, original.topicId?.uuidString)
            XCTAssertEqual(card.actions.first { $0.id == "copy" }?.label, "复制")
            XCTAssertEqual(card.actions.first { $0.id == "copy" }?.symbol, "doc.on.doc")
        }
    }

    func testPluginPopupTranslatesOnlyHostText() async throws {
        let topic = TopicConfig(serverId: UUID(), topic: "example", label: "")
        let spec = try PopupSpec.parse(.object(["title": .string("Untitled topic · Example"), "state": .string("Dismiss")]))
        func request(label: String) -> PluginPopupRequest {
            PluginPopupRequest(pluginId: "com.example.fixture", source: "local", pluginName: "Example",
                                         spec: spec, topicId: topic.id, messageId: "one", label: label)
        }
        let original = request(label: topic.localizedLabel).content
        try withLanguage(["Untitled topic": "无标题主题", "Dismiss": "关闭"]) {
            let translated = request(label: topic.localizedLabel).content
            XCTAssertEqual(translated.header, "无标题主题 · Example")
            XCTAssertEqual(translated.title, original.title)
            XCTAssertEqual(translated.plugin, original.plugin)
            XCTAssertEqual(translated.key, original.key)
            XCTAssertEqual(translated.buttons.first { $0.id == "dismiss" }?.label, "关闭")
        }
    }
}

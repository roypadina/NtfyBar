import AppKit
import NtfyBarCore
import XCTest
@testable import NtfyBarApp

/// The bell: what a click opens, its menu, and what its panel lists. No window opens and nothing connects.
@MainActor
final class RecentPanelTests: XCTestCase {
    private var dir: URL!
    private var suite = ""
    private var defaults: UserDefaults!
    private var model: AppModel!
    private var topics: [TopicConfig] = []

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntfybar-panel-\(UUID().uuidString)")
        suite = "ntfybar-panel-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        let store = ConfigStore(directory: dir)
        try store.ensureDirectory()
        var config = Config()
        topics = ["Builds", "Home"].map { TopicConfig(serverId: config.servers[0].id, topic: "ntfybar-demo-\($0.lowercased())", label: $0) }
        config.topics = topics
        try store.saveConfig(config)
        model = AppModel(engine: try Engine(store: store))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: dir)
    }

    private func add(_ id: String, topic: Int = 0, time: Int64, title: String = "Title", click: String? = nil, read: Bool = false) {
        let n = NtfyMessage(id: id, time: time, topic: "demo", title: title, message: "Body", click: click)
        model.engine.history.insert(Message(topicId: topics[topic].id, ntfy: n, receivedAt: Date(), isCatchUp: false, read: read,
                                             raw: String(decoding: try! JSONEncoder().encode(n), as: UTF8.self)))
        model.engine.refreshCounters()
    }

    private func list() -> RecentList { RecentList(model: model, defaults: defaults) }
    private func ids(_ list: RecentList) -> [String] { list.messages.map(\.ntfy.id) }

    // MARK: clicks

    func testWhichClickIsSecondary() {
        XCTAssertFalse(StatusItem.isSecondary(.leftMouseUp, []))
        XCTAssertTrue(StatusItem.isSecondary(.rightMouseUp, []))
        XCTAssertTrue(StatusItem.isSecondary(.leftMouseUp, .control))
        XCTAssertFalse(StatusItem.isSecondary(.leftMouseUp, [.option, .command]))
        XCTAssertFalse(StatusItem.isSecondary(nil, []), "VoiceOver's press has no mouse event")
    }

    func testClickRoutingInBothSettings() {
        func opens(_ setting: BellOpens, _ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) -> BellOpens {
            setting.opened(secondary: StatusItem.isSecondary(type, flags))
        }
        XCTAssertEqual(opens(.panel, .leftMouseUp), .panel)
        XCTAssertEqual(opens(.panel, .rightMouseUp), .menu)
        XCTAssertEqual(opens(.panel, .leftMouseUp, .control), .menu)
        XCTAssertEqual(opens(.menu, .leftMouseUp), .menu)
        XCTAssertEqual(opens(.menu, .rightMouseUp), .panel)
        XCTAssertEqual(opens(.menu, .leftMouseUp, .control), .panel)
    }

    func testTheBellSaysHowToReachTheOtherOne() {
        XCTAssertEqual(StatusItem.label(unread: 0, paused: false, opens: .panel), "NtfyBar. Right-click or Control-click for the menu")
        XCTAssertEqual(StatusItem.label(unread: 3, paused: true, opens: .menu), "NtfyBar, 3 unread, paused. Right-click or Control-click for recent messages")
    }

    /// The rows of 1.15's menu, in its order.
    func testMenuIsUnchanged() throws {
        add("1", time: 10, title: "Deployed", click: "https://example.com")
        let menu = StatusItem.makeMenu(model)
        let rows = menu.items.filter { !$0.title.hasPrefix("What's New in NtfyBar") }.map { $0.isSeparatorItem ? "-" : ($0.isAlternate ? "⌥ " : "") + $0.title }
        XCTAssertEqual(rows, ["Connecting…", "Recent", "Publish…", "Mark All Read", "Dismiss All Popups", "Pause Notifications", "History…", "-",
                              Updates.menuTitle, "Settings…", "-", FeedbackKind.bug.menuTitle, "⌥ Show Feedback Prompt Now", FeedbackKind.feature.menuTitle, "-",
                              "About NtfyBar", "NtfyBar Guide", "⌥ Show All What's New Pages", "Support on Ko-fi ☕", "⌥ Show Support Prompt Now", "-", "Quit NtfyBar"])
        XCTAssertFalse(menu.items[0].isEnabled, "the state is a line, not a command")
        XCTAssertEqual(menu.items[1].submenu?.items.map(\.title), ["Copy Latest Message", "Open Latest Link", "", model.recentTitle(model.engine.recent[0])])
        XCTAssertEqual(menu.items[5].submenu?.items.map(\.title), ["For 15 Minutes", "For 1 Hour", "Until Resumed"])
        model.engine.markAllRead()
        XCTAssertEqual(StatusItem.makeMenu(model).items.first { $0.title == "Mark All Read" }?.isEnabled, false)
    }

    // MARK: list

    func testFilterIsRememberedAndTheSearchIsNot() {
        add("1", topic: 0, time: 1)
        add("2", topic: 1, time: 2)
        let first = list()
        XCTAssertEqual(ids(first), ["2", "1"])
        first.filter = HistoryFilter(topicId: topics[1].id, unreadOnly: true, text: "nothing like it")
        XCTAssertTrue(first.messages.isEmpty)
        let second = list()
        XCTAssertEqual(second.filter, HistoryFilter(topicId: topics[1].id, unreadOnly: true))
        XCTAssertEqual(ids(second), ["2"])
        second.filter = HistoryFilter()
        XCTAssertEqual(list().filter, HistoryFilter())
    }

    func testARemovedTopicLeavesTheFilter() throws {
        let first = list()
        first.filter = HistoryFilter(topicId: topics[1].id, unreadOnly: true)
        try model.engine.update { $0.topics.removeLast() }
        XCTAssertEqual(list().filter, HistoryFilter(unreadOnly: true))
    }

    func testPagesLoadAsTheListIsReached() {
        for i in 0..<120 { add("m\(i)", time: Int64(i), read: true) }
        let list = list()
        XCTAssertEqual(list.messages.count, 50)
        XCTAssertTrue(list.hasMore)
        list.loadMore()
        list.loadMore()
        XCTAssertEqual(list.messages.count, 120)
        XCTAssertFalse(list.hasMore)
        list.loadMore()
        XCTAssertEqual(Set(ids(list)).count, 120)
        add("new", time: 1000)
        list.reload()
        XCTAssertEqual(list.messages.count, 120, "as many as were loaded")
        XCTAssertEqual(ids(list).first, "new")
        XCTAssertTrue(list.hasMore)
        list.loadMore()
        XCTAssertEqual(list.messages.count, 121)
    }

    /// Opening reads it, and it stays under "Unread" until it is closed.
    func testOpeningReadsAndKeepsTheRow() {
        add("1", time: 1)
        add("2", time: 2)
        add("3", time: 3)
        let list = list()
        list.filter.unreadOnly = true
        let middle = list.messages[1]
        list.toggle(middle)
        XCTAssertEqual(list.open, middle.id)
        XCTAssertEqual(ids(list), ["3", "2", "1"])
        XCTAssertTrue(list.messages[1].read)
        XCTAssertEqual(model.engine.unreadCount, 2)
        list.toggle(list.messages[1])
        XCTAssertNil(list.open)
        XCTAssertEqual(ids(list), ["3", "1"])
    }

    func testMarkAllReadIsForWhatIsShown() {
        add("1", topic: 0, time: 1)
        add("2", topic: 1, time: 2)
        let list = list()
        list.filter.topicId = topics[0].id
        XCTAssertTrue(list.hasUnread)
        model.engine.markRead(matching: list.filter)
        XCTAssertFalse(list.hasUnread)
        XCTAssertEqual(model.engine.unread, [UnreadCount(topicId: topics[1].id, priority: model.engine.unread[0].priority, count: 1)])
    }

    func testArrowsStopAtTheEndsAndLoadMore() {
        for i in 0..<60 { add("m\(i)", time: Int64(i), read: true) }
        let list = list()
        list.move(1)
        XCTAssertEqual(list.cursor, list.messages[0].id, "the first press lands on the first row")
        list.move(-1)
        XCTAssertEqual(list.cursor, list.messages[0].id)
        for _ in 0..<49 { list.move(1) }
        XCTAssertEqual(list.messages.count, 60)
        for _ in 0..<20 { list.move(1) }
        XCTAssertEqual(list.cursor, list.messages[59].id)
    }

    func testDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_700_000_000)  // 14 November 2023, 22:13 UTC
        for (i, daysAgo) in [0, 0, 1, 3, 400].enumerated() { add("d\(i)", time: 1_700_000_000 - Int64(daysAgo) * 86_400 - Int64(i)) }
        let days = RecentList.days(list().messages, now: now, calendar: calendar)
        XCTAssertEqual(days.map(\.messages.count), [2, 1, 1, 1])
        XCTAssertEqual(days.prefix(2).map(\.title), ["Today", "Yesterday"])
        XCTAssertFalse(days[2].title.contains("2023"))
        XCTAssertTrue(days[3].title.contains("2022"), "another year says so")
    }

    func testWordsOfAFilter() {
        XCTAssertEqual(RecentList.words(HistoryFilter(unreadOnly: true, text: "disk"), topic: "Home"), "unread messages from Home with “disk”")
        XCTAssertEqual(RecentList.words(HistoryFilter(text: "disk"), topic: nil), "messages with “disk”")
    }
}

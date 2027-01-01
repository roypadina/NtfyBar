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
        config.servers = [ServerConfig(url: "https://qa.invalid")]  // update/mute open streams: never a real server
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

    func testBellMenuOrderAndRecentActions() throws {
        add("1", time: 10, title: "Deployed", click: "https://example.com")
        let menu = StatusItem.makeMenu(model)
        let rows = menu.items.filter { !$0.title.hasPrefix("What's New in NtfyBar") }.map { $0.isSeparatorItem ? "-" : ($0.isAlternate ? "⌥ " : "") + $0.title }
        XCTAssertEqual(rows, ["Connecting…", "Recent", "Publish…", "Mark All Read", "Dismiss All Popups", "Pause Notifications", "History…", "Open Downloads", "-",
                              Updates.menuTitle, "Settings…", "-", FeedbackKind.bug.menuTitle, "⌥ Show Feedback Prompt Now", FeedbackKind.feature.menuTitle, "-",
                              "About NtfyBar", "NtfyBar Guide", "⌥ Show All What's New Pages", "Support on Ko-fi ☕", "⌥ Show Support Prompt Now", "-", "Quit NtfyBar"])
        XCTAssertFalse(menu.items[0].isEnabled, "the state is a line, not a command")
        XCTAssertEqual(menu.items[1].submenu?.items.map(\.title), ["Copy Latest Message", "Open Latest Link", "", model.recentTitle(model.engine.recent[0])])
        XCTAssertEqual(menu.items[1].submenu?.items.last?.submenu?.items.map(\.title), ["Copy", "Copy for Agent", "Open", "Show Its Popup Again"])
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
        XCTAssertEqual(list.unread, 1)
        XCTAssertEqual(list.markTitle, "Mark 1 Read")
        model.markRead(list.scope)
        list.reload()
        XCTAssertEqual(list.unread, 0)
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

    // MARK: actions

    func testUndoOfABulkMark() {
        for i in 0..<3 { add("\(i)", topic: i % 2, time: Int64(i)) }
        add("read", time: 9, read: true)
        model.markRead(HistoryFilter())
        XCTAssertEqual(model.engine.unreadCount, 0)
        XCTAssertEqual(model.undo.offer?.text, "Marked 3 read")
        model.undo.undo()
        XCTAssertEqual(model.engine.unreadCount, 3)
        XCTAssertNil(model.undo.offer)
        model.engine.markAllRead()
        model.markRead(HistoryFilter())
        XCTAssertNil(model.undo.offer, "nothing marked, nothing to undo")
    }

    func testUndoIsOfferedForAWhile() async throws {
        add("1", time: 1)
        model.undo.seconds = 0.05
        model.markRead(HistoryFilter())
        XCTAssertNotNil(model.undo.offer)
        for _ in 0..<100 where model.undo.offer != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(model.undo.offer)
        XCTAssertEqual(UndoOffer().seconds, 10)
    }

    func testMarkADay() throws {
        let noon = try XCTUnwrap(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_700_000_000)))
        let time = Int64(noon.timeIntervalSince1970)
        add("today", time: time)
        add("before", time: time - 86_400)
        let list = list()
        list.markDay(RecentList.days(list.messages)[0].start)
        XCTAssertEqual(model.engine.history.page(HistoryFilter(unreadOnly: true), limit: 9).map(\.ntfy.id), ["before"])
    }

    func testDeleteMovesTheCursorAndCanBeUndone() {
        for i in 1...3 { add("\(i)", time: Int64(i)) }
        let list = list()
        list.cursor = list.messages[1].id
        list.delete(list.messages[1])
        XCTAssertEqual(ids(list), ["3", "1"])
        XCTAssertEqual(list.cursor, list.messages[1].id)
        list.delete(list.messages[1])
        XCTAssertEqual(list.cursor, list.messages[0].id, "the last one: up")
        model.undo.undo()
        list.reload()
        XCTAssertEqual(ids(list), ["3", "1"])
        XCTAssertEqual(model.engine.unreadCount, 2, "back unread, as it was")
    }

    func testMuteTimes() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let night = Date(timeIntervalSince1970: 1_700_000_000)  // 14 November 2023, 22:13 UTC
        XCTAssertEqual(MuteTime.hour.until(night), night.addingTimeInterval(3600))
        XCTAssertEqual(MuteTime.tomorrow.until(night, calendar: calendar), Date(timeIntervalSince1970: 1_700_035_200), "15 November, 8:00")
        XCTAssertEqual(MuteTime.always.until(night), .distantFuture)
        XCTAssertEqual(MuteTime.words(.distantFuture, now: night), "until you turn it back on")
    }

    func testCardMenu() throws {
        add("old", time: 1)
        add("new", time: 2, click: "https://example.com")
        let list = list(), m = list.messages[0]
        func titles(_ menu: NSMenu) -> [String] { menu.items.map { $0.isSeparatorItem ? "-" : $0.title } }
        XCTAssertEqual(titles(list.menu(m)), ["Open Link", "Copy Message", "Copy Title", "Copy Link", "Copy for Agent", "-", "Mark Read", "Mark Older as Read", "-",
                                              "Show Its Popup Again", "Open in History", "Mute This Topic", "-", "Delete from History"])
        XCTAssertEqual(list.menu(m).items.filter { !$0.keyEquivalent.isEmpty }.map(\.keyEquivalent), ["c", "r", "\u{8}"])
        XCTAssertTrue(list.menu(m).items.allSatisfy { $0.keyEquivalent.isEmpty || $0.keyEquivalentModifierMask.isEmpty })
        let history = MessageMenu.make(m, model: model, list: HistoryFilter(), inPanel: false, copy: {}, delete: {})
        XCTAssertEqual(titles(history), titles(list.menu(m)).filter { $0 != "Open in History" })
        XCTAssertTrue(history.items.allSatisfy(\.keyEquivalent.isEmpty), "History has no such keys")
        XCTAssertFalse(titles(list.menu(list.messages[1])).contains("Open Link"))
        XCTAssertEqual(list.menu(list.messages[1]).items.first { $0.title == "Mark Older as Read" }?.isEnabled, false, "nothing is older")

        model.engine.mute(m.topicId, until: .distantFuture)
        XCTAssertTrue(titles(list.menu(m)).contains("Unmute This Topic (muted until you turn it back on)"))
        XCTAssertTrue(model.engine.config.topics[0].isMuted(at: Date()))
        model.engine.mute(m.topicId, until: nil)
        XCTAssertTrue(titles(list.menu(m)).contains("Mute This Topic"))
    }

    func testAgentCopyKeepsMessageAndPopupState() throws {
        add("received", time: 1)
        let list = list(), message = try XCTUnwrap(list.messages.first)
        let performer = model.performer
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        performer.pasteboard = board
        let config = model.engine.config
        let support = model.engine.supportPrompt.actions

        let item = try XCTUnwrap(list.menu(message).items.first { $0.title == "Copy for Agent" })
        XCTAssertEqual(item.keyEquivalent, "")
        XCTAssertTrue(NSApplication.shared.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        XCTAssertTrue(try XCTUnwrap(board.string(forType: .string)).contains("Commands may not read"))
        XCTAssertEqual(model.agentCopy.messageID, message.id)
        XCTAssertNotNil(list.menu(message).items.first { $0.title == "Copied" })

        let menuSteps = model.engine.history.steps(for: [message])[message.id, default: []]
        let request = model.request(for: message)
        let state = PopupState(PopupContent.forMessage(request))
        let timer = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        defer { timer.cancel() }
        state.timer = timer
        state.snooze = { _ in XCTFail("Copy must not snooze the popup") }
        performer.prepareAgentCopy(request, in: state)
        let view = PopupView(state: state)
        let card = view.card(state)
        XCTAssertFalse(card.actions.contains { $0.id == card.agentCopy?.id })
        let agentCopy = try XCTUnwrap(card.agentCopy)
        XCTAssertFalse(agentCopy.prominent)
        XCTAssertEqual(card.withAgentCopyInMenu(card.actions).first { $0.id == "ntfybar.snooze" }?.menuTail?.title, "Copy for Agent")
        agentCopy.perform()
        XCTAssertEqual(view.card(state).agentCopy?.label, "Copied")
        XCTAssertEqual(view.card(state).agentCopy?.systemImage, "checkmark")
        XCTAssertFalse(timer.isCancelled)
        XCTAssertNotNil(state.timer)
        XCTAssertEqual(model.engine.history.message(topicId: message.topicId, id: message.ntfy.id), message)
        let steps = model.engine.history.steps(for: [message])[message.id, default: []]
        for copySteps in [menuSteps, Array(steps.dropFirst(menuSteps.count))] {
            XCTAssertEqual(copySteps.map(\.what), [.acted])
            XCTAssertEqual(copySteps.map(\.who), [.you])
            XCTAssertEqual(copySteps.map(\.code), ["agent"])
        }
        XCTAssertEqual(model.engine.supportPrompt.actions, support)
        XCTAssertEqual(model.engine.config, config)
        XCTAssertNil(model.undo.offer)

        var sent = message
        sent.sent = true
        XCTAssertNil(model.agentCopyItem(for: sent))
        let sentRequest = model.request(for: sent)
        let sentState = PopupState(PopupContent.forMessage(sentRequest))
        performer.prepareAgentCopy(sentRequest, in: sentState)
        XCTAssertNil(view.card(sentState).agentCopy)
        XCTAssertNil(view.card(PopupState(PopupContent.flood(topicId: message.topicId, label: "Builds", count: 7))).agentCopy)
        let plugin = try PopupSpec.parse(JSONValue.parse(#"{"title":"A plugin popup","blocks":[]}"#)!)
            .content(key: "popup", label: "Builds", pluginName: "Demo", topicId: message.topicId, messageId: message.ntfy.id)
        XCTAssertNil(view.card(PopupState(plugin)).agentCopy)
    }

    // MARK: topics in the panel

    func testATopicLeftOutOfThePanel() throws {
        add("1", topic: 0, time: 1)
        add("2", topic: 1, time: 2)
        let first = list()
        first.filter.topicId = topics[1].id
        try model.engine.update { $0.topics[1].inPanel = false }
        let list = list()
        XCTAssertNil(list.filter.topicId, "the remembered topic is gone from the panel")
        XCTAssertEqual(ids(list), ["1"])
        XCTAssertEqual(model.engine.panelUnread.map(\.topicId), [topics[0].id])
        XCTAssertEqual(list.markTitle, "Mark All Read")
        model.markRead(list.scope)
        XCTAssertEqual(model.engine.unreadCount, 1, "the hidden topic stays unread, in History")
    }
}

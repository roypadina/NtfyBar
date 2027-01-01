import AppKit
import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

/// Messages and NtfyBar notices through a filter, a page at a time.
@MainActor @Observable
final class RecentList {
    static let page = 50
    private static let filterKey = "recentPanelFilter"

    let model: AppModel
    @ObservationIgnored private let defaults: UserDefaults?
    let inPanel: Bool
    private var pageSize: Int { inPanel ? Self.page : 200 }
    private var pageMessages: [Message] = []
    private(set) var messages: [Message] = []
    private(set) var steps: [Message.ID: [NoticeStep]] = [:]
    private(set) var items: [HistoryItem] = []
    /// An older message exists beyond the loaded pages.
    private(set) var hasMore = false
    /// The open row. It stays while it is open, also when reading it takes it out of the filter.
    private(set) var open: String?
    /// Where the arrows are.
    var cursor: String?
    var filter: HistoryFilter {
        didSet {
            guard filter != oldValue else { return }
            defaults?.set(try? JSONEncoder().encode(filter), forKey: Self.filterKey)
            (pageMessages, open, cursor) = ([], nil, nil)
            reload()
        }
    }
    /// Copied ✓ and Failed ✗ live here, as on a popup.
    @ObservationIgnored private var states: [String: PopupState] = [:]

    var engine: Engine { model.engine }

    init(model: AppModel, defaults: UserDefaults = .standard) {
        self.model = model
        self.defaults = defaults
        inPanel = true
        filter = defaults.data(forKey: Self.filterKey).flatMap { try? JSONDecoder().decode(HistoryFilter.self, from: $0) } ?? HistoryFilter()
        if let id = filter.topicId, model.engine.config.topic(id)?.inPanel != true { filter.topicId = nil }  // removed or left out since
        reload()
    }

    init(history model: AppModel) {
        self.model = model
        defaults = nil
        inPanel = false
        filter = HistoryFilter()
        reload()
    }

    /// `filter` without the topics Settings leaves out.
    var scope: HistoryFilter {
        var scope = filter
        if inPanel { scope.hidden = engine.hiddenInPanel }
        return scope.resolvingTopics(in: engine.config)
    }
    /// Unread messages the filter lets through, on pages not loaded yet too: what Mark Read marks.
    private(set) var unread = 0

    /// As many as were loaded: something arrived, was read or was cleared.
    func reload() {
        let limit = max(pageMessages.count, pageSize)
        let scope = scope
        let fresh = engine.history.page(scope, limit: limit + 1)
        pageMessages = Array(fresh.prefix(limit))
        unread = engine.history.unreadCount(matching: scope)
        hasMore = fresh.count > limit
        updateMessages()
    }

    func topicsChanged() {
        if let topicID = filter.topicId,
           let topic = engine.config.topic(topicID), !inPanel || topic.inPanel {
            reload()
        } else if filter.topicId != nil {
            filter.topicId = nil
        } else {
            reload()
        }
    }

    private func updateMessages() {
        let kept = messages.first { $0.id == open }
        messages = pageMessages
        if let kept, !messages.contains(where: { $0.id == kept.id }),
           let now = engine.history.message(topicId: kept.topicId, id: kept.ntfy.id) {
            messages.insert(now, at: messages.firstIndex { $0.ntfy.time <= now.ntfy.time } ?? messages.count)
        }
        steps = engine.history.steps(for: messages)
        refreshActions()
        refreshItems()
    }

    func refreshItems() {
        let merged = HistoryItem.merge(messages, notices: model.notices.entries, beforeNextPage: hasMore ? pageMessages.last?.date : nil,
                                       filter: filter, config: engine.config, inPanel: inPanel)
        guard merged != items else { return }
        let old = items
        items = merged
        let listed = Set(merged.map(\.id))
        if let open, !listed.contains(open) { self.open = nil }
        // Its card left the list: select the next old neighbor still listed, or the one above.
        if let cursor, !listed.contains(cursor), let at = old.firstIndex(where: { $0.id == cursor }) {
            self.cursor = (old.dropFirst(at + 1).first { listed.contains($0.id) } ?? old.prefix(at).last { listed.contains($0.id) })?.id
        }
    }

    var current: HistoryItem? { items.first { $0.id == cursor } }

    func status(for m: Message) -> HistoryStatusLine? {
        HistoryStatusLine.message(steps: steps[m.id] ?? [], read: m.read,
                                  backAt: m.read ? nil : PopupPanel.snoozedUntil(topicId: m.topicId, messageId: m.ntfy.id),
                                  showing: PopupPanel.isShowing(topicId: m.topicId, messageId: m.ntfy.id))
    }

    /// "Mark All Read", or with a filter on how many that is.
    var markTitle: String { filter == HistoryFilter() ? localized("Mark All Read") : localized("Mark \(unread) Read") }

    /// One day of what the filter shows.
    func markDay(_ start: Date, calendar: Calendar = .current) {
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        model.markRead(scope, times: Int64(start.timeIntervalSince1970)..<Int64(end.timeIntervalSince1970))
    }

    func delete(_ m: Message) { delete(.message(m)) }

    func delete(_ item: HistoryItem) {
        switch item {
        case .message(let message):
            model.delete(message)
            reload()
        case .notice(let notice):
            model.notices.delete(notice, undo: model.undo)
            refreshItems()
        }
    }

    /// "Copied ✓" shows on the card's own button.
    func copy(_ m: Message) {
        if inPanel { model.performer.handle(RecentRow.copyButton(m), in: state(m)) } else { model.performer.copy(AppModel.copyText(m), for: m) }
    }

    func menu(_ m: Message) -> NSMenu {
        MessageMenu.make(m, model: model, list: scope, inPanel: inPanel, copy: { self.copy(m) }, delete: { self.delete(m) })
    }

    func noticeMenu(_ notice: NoticeEntry) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: localized("Delete from History")) { self.delete(.notice(notice)) })
        return menu
    }

    func loadMore() {
        guard hasMore, let last = pageMessages.last else { return }
        let next = engine.history.page(scope, before: last, limit: pageSize + 1)
        hasMore = next.count > pageSize
        pageMessages += next.prefix(pageSize)
        updateMessages()
    }

    func toggle(_ m: Message) { toggle(.message(m)) }

    /// Opening a message reads it, as its popup does.
    func toggle(_ item: HistoryItem) {
        let wasOpenMessage = messages.contains { $0.id == open }
        cursor = item.id
        open = open == item.id ? nil : item.id
        if open == item.id, let message = item.message { model.setRead(message, true) }
        // The old message may have stayed only because it was open under Unread.
        if item.message != nil || wasOpenMessage { reload() }
    }

    /// Return: its link, else the row. Never a button the sender made up (`PopupContent.forMessage`).
    func openLink(_ item: HistoryItem) -> Bool {
        guard let message = item.message else { return false }
        let state = state(message)
        guard let link = state.content.buttons.first(where: { $0.id == "open" }) else { return false }
        model.performer.handle(link, in: state)
        return true
    }

    func move(_ step: Int) {
        guard !items.isEmpty else { return }
        let at = items.firstIndex { $0.id == cursor }
        let next = at.map { min(max($0 + step, 0), items.count - 1) } ?? 0
        cursor = items[next].id
        if next == items.count - 1 { loadMore() }
    }

    func state(_ m: Message) -> PopupState {
        if let state = states[m.id] { return state }
        let state = PopupState(content(for: m), style: .hairline)
        state.isListRow = true
        model.performer.watchPicture(state)
        model.performer.prepareLinks(in: state)
        if !m.sent { state.snooze = { [weak model] in model?.performer.snooze(m, seconds: $0) } }
        state.expanded = true  // the whole message
        states[m.id] = state
        return state
    }

    private func content(for m: Message) -> PopupContent {
        PopupContent.forMessage(model.request(for: m)).forList()
    }

    func refreshActions() {
        for message in messages {
            guard let state = states[message.id] else { continue }
            let current = content(for: message)
            if state.content != current { state.content = current }
        }
    }

    /// Both kinds share the same day headings. Only messages can be marked read.
    struct Day: Identifiable {
        let title: String
        let start: Date
        var items: [HistoryItem]
        var messages: [Message] { items.compactMap(\.message) }
        var id: Date { start }
    }

    static func days(_ messages: [Message], now: Date = Date(), calendar: Calendar = .current) -> [Day] {
        days(messages.map(HistoryItem.message), now: now, calendar: calendar)
    }

    static func days(_ items: [HistoryItem], now: Date = Date(), calendar: Calendar = .current) -> [Day] {
        var out: [Day] = []
        for item in items {
            let start = calendar.startOfDay(for: item.date)
            if start != out.last?.start { out.append(Day(title: title(start, now: now, calendar: calendar), start: start, items: [])) }
            out[out.count - 1].items.append(item)
        }
        return out
    }

    private static func title(_ day: Date, now: Date, calendar: Calendar) -> String {
        let today = calendar.startOfDay(for: now)
        if day == today { return localized("Today") }
        if day == calendar.date(byAdding: .day, value: -1, to: today) { return localized("Yesterday") }
        let sameYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
        return day.formatted(sameYear ? .dateTime.weekday(.wide).day().month(.wide) : .dateTime.day().month(.wide).year())
    }

    /// "unread messages from Home server with “disk”": what an empty list, and Mark All Read, are about.
    static func words(_ filter: HistoryFilter, topic: String?) -> String {
        switch (filter.unreadOnly, topic, filter.text.isEmpty) {
        case (false, nil, true): localized("messages")
        case (false, nil, false): localized("messages with “\(filter.text)”")
        case (false, let topic?, true): localized("messages from \(topic)")
        case (false, let topic?, false): localized("messages from \(topic) with “\(filter.text)”")
        case (true, nil, true): localized("unread messages")
        case (true, nil, false): localized("unread messages with “\(filter.text)”")
        case (true, let topic?, true): localized("unread messages from \(topic)")
        case (true, let topic?, false): localized("unread messages from \(topic) with “\(filter.text)”")
        }
    }
}

/// The bell's panel: how things are, the filters, the messages by day, and the ways out.
struct RecentPanelView: View {
    static let size = CGSize(width: 430, height: 724)

    @State var list: RecentList
    /// The screen's room under the menu bar (`StatusItem`).
    var height = Self.size.height
    /// Renders: a connection the engine isn't in.
    var connection: StatusSummary.Connection?

    @State private var scroll = PDScroll()
    /// The banners' and filters' height under the header.
    @State private var barHeight: CGFloat = 84
    @FocusState private var focus: Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let theme = Theme.look

    private enum Field { case list, search }
    private var engine: Engine { list.engine }
    private var status: StatusSummary.Connection { connection ?? StatusSummary.connection(config: engine.config, states: engine.streamStates) }
    private var topicName: String? { list.filter.topicId.map(list.model.label) }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                content
                VStack(spacing: 0) {
                    header
                    bar.background(theme.window)
                        .background(GeometryReader { g in Color.clear.onAppear { barHeight = g.size.height }.onChange(of: g.size.height) { barHeight = $1 } })
                }
            }
            footer
        }
        .background {  // both header sizes, and the search from anywhere
            Group {
                Button("Reconnect") { engine.reconnectAll() }.keyboardShortcut("r")
                Button("Search") { focus = .search }.keyboardShortcut("f")
            }
            .opacity(0).accessibilityHidden(true)
        }
        .frame(width: Self.size.width, height: height)
        .background(theme.window)
        .fontDesign(.rounded).tint(theme.accent).foregroundStyle(theme.ink)
        .environment(\.pdTheme, theme)
        .onChange(of: engine.historyChanges) { list.reload() }
        .onChange(of: PopupPanel.presentation.changes) { list.refreshActions() }
        .onChange(of: engine.config.topics) { list.topicsChanged() }
        .onChange(of: list.model.notices.entries, initial: true) { list.refreshItems() }
    }

    // MARK: header

    private var header: some View {
        let unread = engine.panelUnread
        func count(_ priorities: ClosedRange<Int>) -> Int { unread.filter { priorities.contains($0.priority) }.reduce(0) { $0 + $1.count } }
        let counts = [PDCount(.fix, count(5...5), words: localized("urgent")), PDCount(.turn, count(4...4), words: localized("high")), PDCount(.news, count(0...3), words: localized("other"))]
        let all = unread.reduce(0) { $0 + $1.count }
        return PDHeader(all > 0 ? (all == 1 ? localized("1 unread message") : localized("\(all) unread messages")) : engine.recent.isEmpty ? localized("No messages yet") : localized("All read"),
                        counts: counts, tip: counts.filter { $0.count > 0 }.map { "\($0.count) \($0.words)" }.joined(separator: " · "),
                        status: PDStatus(status.problem == .settings ? localized("Not connected") : status.text, problem: status.problem != nil, tip: localized("Reconnect now (⌘R)")),
                        scroll: scroll, refresh: { engine.reconnectAll() }) {
            Text(verbatim: "NtfyBar").font(PDType.heading).foregroundStyle(theme.accent)
        } more: {
            PDMenuButton { StatusItem.makeMenu(list.model) } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 16, weight: .semibold)).foregroundStyle(theme.accent).accessibilityLabel("More")
            }
            .pdTip(localized("More: Pause Notifications, Settings, Quit"))
        }
    }

    // MARK: banners and filters

    private var bar: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let paused = StatusSummary.paused(config: engine.config, now: Date()) {
                PDBanner(localized("\(paused). Messages still come in here."), symbol: "bell.slash.fill", role: .waiting) {
                    Button("Resume") { list.model.pause(until: nil) }.pdButton(tip: localized("Show notifications and popups again"))
                }
            }
            switch status.problem {
            case .settings:
                PDBanner(status.text) {
                    Button("Open Settings") { SettingsWindow.show(.servers) }.pdButton(tip: localized("Settings › Servers"))
                }
            case .reconnecting:
                PDBanner(localized("Connection lost. New messages come in once it is back."), symbol: "wifi.slash") {
                    Button("Try Now") { engine.reconnectAll() }.pdButton(tip: localized("Reconnect now (⌘R)"))
                }
            case nil: EmptyView()
            }
            if let topic = mutedTopic, let until = topic.mutedUntil {
                PDBanner(localized("\(topic.localizedLabel) is muted \(MuteTime.words(until, now: Date()))."), symbol: "bell.slash.fill", role: .waiting) {
                    Button("Unmute") { engine.mute(topic.id, until: nil) }.pdButton(tip: localized("Alerts and sounds for this topic again"))
                }
            }
            HStack(spacing: PDSpace.gap) {
            HStack(spacing: PDSpace.gap) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.secondaryInk).accessibilityHidden(true)
                TextField("Search", text: $list.filter.text, prompt: example(localized("Search"))).textFieldStyle(.plain).font(PDType.font(13)).focused($focus, equals: .search)
                    .onKeyPress(keys: [.downArrow, .return]) { _ in
                        focus = .list
                        list.move(0)
                        return .handled
                    }
                if !list.filter.text.isEmpty {
                    Button { list.filter.text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(theme.secondaryInk) }
                        .buttonStyle(.plain).pdTip(localized("Clear the search")).accessibilityLabel("Clear the search")
                }
            }
            .padding(.horizontal, 9).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: PDRadius.chip, style: .continuous).fill(theme.soft))
            .overlay(RoundedRectangle(cornerRadius: PDRadius.chip, style: .continuous).strokeBorder(focus == .search ? theme.accent : theme.stroke))
            if list.unread > 0 {
                Button(list.markTitle, systemImage: "checkmark") { list.model.markRead(list.scope) }
                    .pdButton(.tinted, tip: markTip).fixedSize().accessibilityHint(markTip)
            }
            }
            HStack(spacing: PDSpace.gap) {
                let shown = engine.panelUnread.filter { list.filter.topicId == nil || $0.topicId == list.filter.topicId }.reduce(0) { $0 + $1.count }
                chip(localized("All"), chosen: !list.filter.unreadOnly, tip: localized("Show read and unread messages")) { list.filter.unreadOnly = false }
                chip(Self.unreadChip, count: shown, chosen: list.filter.unreadOnly, tip: localized("Show unread messages only")) { list.filter.unreadOnly = true }
                Spacer(minLength: 4)
                PDMenuButton(menu: topicMenu) { PDChip(topicName.map(Self.short) ?? localized("All Topics"), chosen: topicName != nil, chevron: true) }
                    .pdTip(localized("Show one topic, or all")).accessibilityLabel("Topic").accessibilityValue(topicName ?? localized("All Topics"))
            }
        }
        .padding(.horizontal, PDSpace.edge).padding(.vertical, 9)
    }

    private var mutedTopic: TopicConfig? {
        list.filter.topicId.flatMap(engine.config.topic).flatMap { $0.isMuted(at: Date()) ? $0 : nil }
    }

    private var markTip: String {
        if list.filter == HistoryFilter() { return localized("Mark every message here read") }
        let words = RecentList.words(HistoryFilter(topicId: list.filter.topicId, unreadOnly: true, text: list.filter.text), topic: topicName)
        return localized("Mark all \(words) read")
    }

    /// After its number: "2 Unread". Its own entry, because Chinese puts a measure word between the two.
    static var unreadChip: String { String(localized: "unread.chip", defaultValue: "Unread", bundle: Texts.bundle) }

    private func chip(_ title: String, count: Int? = nil, chosen: Bool, tip: String, choose: @escaping () -> Void) -> some View {
        Button(action: choose) { PDChip(title, count: count, chosen: chosen) }.buttonStyle(.plain).pdTip(tip)
            .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    /// A chip never shrinks: a long label is cut, and whole in the menu.
    private static func short(_ label: String) -> String { label.count > 24 ? label.prefix(23) + "…" : label }

    private func topicMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ id: UUID?, unread: Int) {
            let item = ClosureMenuItem(title: title) { list.filter.topicId = id }
            item.state = list.filter.topicId == id ? .on : .off
            if unread > 0 { item.badge = NSMenuItemBadge(count: unread) }
            menu.addItem(item)
        }
        add(localized("All Topics"), nil, unread: engine.panelUnread.reduce(0) { $0 + $1.count })
        menu.addItem(.separator())
        for topic in engine.config.topics where topic.inPanel {
            add(topic.localizedLabel, topic.id, unread: engine.unread.filter { $0.topicId == topic.id }.reduce(0) { $0 + $1.count })
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: localized("Choose Topics…")) { SettingsWindow.show(.general) })
        return menu
    }

    // MARK: list

    private var content: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: PDSpace.gap) {
                    if list.items.isEmpty { empty }
                    ForEach(RecentList.days(list.items)) { day in
                        HStack {
                            PDHeading(day.title)
                            Spacer()
                            if day.messages.contains(where: { !$0.read }) {
                                Button("Mark Read") { list.markDay(day.start) }.buttonStyle(.plain).font(PDType.meta).foregroundStyle(theme.secondaryInk)
                                    .padding(.top, 8).padding(.trailing, 4).pdTip(localized("Mark what is listed under \(day.title) read"))
                                    .accessibilityLabel("Mark Read: \(day.title)")
                            }
                        }
                        ForEach(day.items) { item in
                            row(item)
                                .pdSelected(focus == .list && list.cursor == item.id)
                                .id(item.id)
                                .onAppear { if item.id == list.items.last?.id { list.loadMore() } }
                        }
                    }
                }
                // One width with or without a scroll bar beside it, so rows never re-wrap.
                .frame(width: Self.size.width - 2 * PDSpace.card).padding(.leading, PDSpace.card).padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id("top")
                .pdScrolls(scroll, bar: barHeight)
            }
            .pdUnderHeader(bar: barHeight)
            .focusable(interactions: .edit).focusEffectDisabled().focused($focus, equals: .list)
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                list.move(press.key == .upArrow ? -1 : 1)
                if let cursor = list.cursor { proxy.scrollTo(cursor) }
                return .handled
            }
            .onKeyPress(keys: [.space, .leftArrow, .rightArrow], phases: .down) { press in
                guard let item = list.current, press.key == .space || (press.key == .rightArrow) != (list.open == item.id) else { return .ignored }
                toggle(item)
                return .handled
            }
            .onKeyPress(.return, phases: .down) { _ in
                guard let item = list.current else { return .ignored }
                if !list.openLink(item) { toggle(item) }
                return .handled
            }
            // "C" and "R": Caps Lock on. U+007F: what the Backspace key sends (`.delete` is U+0008).
            .onKeyPress(keys: ["c", "C", "r", "R", "\u{7F}", .delete, .deleteForward], phases: .down) { press in  // shown in the card's menu
                // Caps Lock and the function flag (forward Delete) don't count.
                guard let item = list.current, press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return .ignored }
                switch press.key {
                case "c", "C":
                    guard let message = item.message else { return .ignored }
                    list.copy(message)
                case "r", "R":
                    guard let message = item.message, !message.sent else { return .ignored }
                    list.model.setRead(message, !message.read)
                default: withAnimation(PDMotion.open(reduceMotion)) { list.delete(item) }
                }
                return .handled
            }
            .onChange(of: list.filter) { proxy.scrollTo("top", anchor: .top) }
            .onAppear { focus = .list }
        }
    }

    @ViewBuilder private func row(_ item: HistoryItem) -> some View {
        switch item {
        case .message(let m):
            RecentRow(message: m, label: list.model.label(for: m.topicId), senderName: engine.config.publish.title,
                      state: list.state(m), isOpen: list.open == m.id,
                      muted: engine.config.topic(m.topicId)?.isMuted(at: Date()) == true, status: list.status(for: m),
                      steps: list.steps[m.id] ?? [], perform: list.model.performer.handle,
                      setRead: { list.model.setRead(m, $0) }, menu: { list.menu(m) }) { toggle(item) }
        case .notice(let notice):
            OwnNoticeRow(notice: notice, list: list) { toggle(item) }
                .padding(.horizontal, PDSpace.inner).padding(.vertical, 2).pdCard()
        }
    }

    private func toggle(_ item: HistoryItem) {
        withAnimation(PDMotion.open(reduceMotion)) { list.toggle(item) }
    }

    @ViewBuilder private var empty: some View {
        if list.filter != HistoryFilter() {
            let words = RecentList.words(list.filter, topic: topicName)
            PDEmpty(localized("Nothing to show"), text: localized("The filter shows only \(words)."), icon: "line.3.horizontal.decrease", role: .quiet) {
                Button("Show All Messages") { list.filter = HistoryFilter() }.pdButton(.filled, tip: localized("Clear the filter and the search"))
            }
        } else if !engine.config.topics.isEmpty, engine.config.topics.allSatisfy({ !$0.inPanel }) {
            PDEmpty(localized("No topics in the panel"), text: localized("Settings › General leaves every topic out of it."), icon: "line.3.horizontal.decrease", role: .quiet) {
                Button("Choose Topics") { SettingsWindow.show(.general) }.pdButton(.filled, tip: localized("Settings › General"))
            }
        } else if engine.config.topics.isEmpty {
            PDEmpty(localized("No topics yet"), text: localized("Add the ntfy topics you want to follow."), icon: "bell.badge", role: .news) {
                Button("Add a Topic") { SettingsWindow.show(.topics) }.pdButton(.filled, tip: localized("Settings › Topics"))
            }
        } else {
            PDEmpty(localized("No messages yet"), text: localized("Messages from your topics will show up here."), icon: "tray", role: .news)
        }
    }

    // MARK: footer

    @ViewBuilder private var footer: some View {
        if let offer = list.model.undo.offer {
            UndoBar(undo: list.model.undo, offer: offer, keys: focus != .search)
        } else {
            if list.model.agentCopy.messageID != nil { AgentCopyBar() }
            ways
        }
    }

    private var ways: some View {
        HStack(spacing: PDSpace.gap) {
            Button("History") { HistoryWindow.show(model: list.model) }.pdButton(tip: localized("Open the window with every message"))
            Button("Publish") { PublishWindow.show(model: list.model) }.pdButton(tip: localized("Send a message to a topic"))
            Button("Settings") { SettingsWindow.show() }.pdButton(tip: localized("Open Settings (⌘,)")).keyboardShortcut(",")
            Spacer(minLength: 4)
        }
        .padding(.horizontal, PDSpace.edge).padding(.vertical, 9)
        .overlay(alignment: .top) { Rectangle().fill(theme.stroke).frame(height: 1) }
    }
}

/// One message on its card: History's row and, under it, its first button, Copy, Mark Read and the rest in a menu; opened, all of it as its popup has it.
struct RecentRow: View {
    let message: Message
    let label: String
    var senderName = ""
    @ObservedObject var state: PopupState
    let isOpen: Bool
    var muted = false
    var status: HistoryStatusLine?
    var steps: [NoticeStep] = []
    let perform: PopupPanel.Perform
    let setRead: (Bool) -> Void
    let menu: () -> NSMenu
    let toggle: () -> Void

    /// Also there when the topic's popups have no Copy button.
    static func copyButton(_ m: Message) -> PopupContent.Button { PopupContent.Button(id: "copy", label: localized("Copy"), action: .copy(AppModel.copyText(m))) }

    var body: some View {
        let popup = PopupView(state: state, perform: perform)
        VStack(alignment: .leading, spacing: 0) {
            let row = HistoryRow(message: message, label: label, senderName: senderName, inPanel: true, isOpen: isOpen, muted: muted, status: status)
            row.contentShape(Rectangle()).onTapGesture(perform: toggle)
                .accessibilityElement(children: .ignore).accessibilityLabel(row.spoken)
                .accessibilityAddTraits(.isButton).accessibilityValue(isOpen ? "Expanded" : "Collapsed").accessibilityAction { toggle() }
            VStack(alignment: .leading, spacing: 8) {
                if isOpen {
                    OpenMessageContent(popup: popup, steps: steps) { actions(popup) }
                } else {
                    actions(popup)
                }
            }
            .padding(.leading, 38).padding(.bottom, isOpen ? 6 : 4)  // level with the words
        }
        .padding(.horizontal, PDSpace.inner).padding(.vertical, 2)
        .pdCard()
        .overlay { RightClickMenu(menu: menu) }
    }

    /// An open message has its own buttons above, Copy too.
    private func actions(_ popup: PopupView) -> some View {
        let own = popup.card(state).actions.filter { !$0.isDismiss && $0.id != "copy" && $0.id != "ntfybar.snooze" }, main = own.first { $0.prominent } ?? own.first
        return HStack(spacing: PDSpace.gap) {
            if !isOpen {
                if let main {
                    Button(action: main.perform) {
                        if let image = main.systemImage { Label(main.label, systemImage: image) } else { Text(main.label) }
                    }
                    .pdButton(.tinted, small: true, tip: main.help).accessibilityLabel(main.accessibilityLabel ?? main.label)
                }
                Button(state.flashed == "copy" ? "Copied ✓" : "Copy") { perform(Self.copyButton(message), state) }
                    .pdButton(main == nil ? .tinted : .quiet, small: true, tip: localized("Copy the message (C)")).fixedSize()
            }
            if !message.sent {
                Button(message.read ? "Mark Unread" : "Mark Read") { setRead(!message.read) }
                    .pdButton(small: true, tip: message.read ? localized("Count it as unread again (R)") : localized("Mark this message read (R)")).fixedSize()
            }
            Spacer(minLength: 0)
            PDMenuButton(menu: menu) {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.look.ink).frame(width: 26, height: 22).contentShape(Rectangle())
            }
            .pdTip(localized("More: mute, delete, open in History")).accessibilityLabel("More")
        }
    }
}

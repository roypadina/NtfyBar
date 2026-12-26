import AppKit
import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

/// What the bell's panel lists: History's messages through a filter, a page at a time.
@MainActor @Observable
final class RecentList {
    static let page = 50
    private static let filterKey = "recentPanelFilter"

    let model: AppModel
    @ObservationIgnored private let defaults: UserDefaults
    private(set) var messages: [Message] = []
    /// The last page was full: there may be more.
    private(set) var hasMore = false
    /// The open row. It stays while it is open, also when reading it takes it out of the filter.
    private(set) var open: String?
    /// Where the arrows are.
    var cursor: String?
    var filter: HistoryFilter {
        didSet {
            guard filter != oldValue else { return }
            defaults.set(try? JSONEncoder().encode(filter), forKey: Self.filterKey)
            (messages, open, cursor) = ([], nil, nil)
            reload()
        }
    }
    /// Copied ✓ and Failed ✗ live here, as on a popup.
    @ObservationIgnored private var states: [String: PopupState] = [:]

    var engine: Engine { model.engine }

    init(model: AppModel, defaults: UserDefaults = .standard) {
        (self.model, self.defaults) = (model, defaults)
        filter = defaults.data(forKey: Self.filterKey).flatMap { try? JSONDecoder().decode(HistoryFilter.self, from: $0) } ?? HistoryFilter()
        if let topic = filter.topicId, model.engine.config.topic(topic) == nil { filter.topicId = nil }  // removed since
        reload()
    }

    /// As many as were loaded: something arrived, was read or was cleared.
    func reload() {
        let limit = max(messages.count, Self.page), kept = open.flatMap { id in messages.first { $0.id == id } }
        var fresh = engine.history.page(filter, limit: limit)
        hasMore = fresh.count == limit
        if let kept, !fresh.contains(where: { $0.id == kept.id }), let now = engine.history.message(topicId: kept.topicId, id: kept.ntfy.id) {
            fresh.insert(now, at: fresh.firstIndex { $0.ntfy.time <= now.ntfy.time } ?? fresh.count)
        }
        messages = fresh
        if let open, !fresh.contains(where: { $0.id == open }) { self.open = nil }
        if let cursor, !fresh.contains(where: { $0.id == cursor }) { self.cursor = nil }
    }

    /// Something the filter lets through is unread, on a page not loaded yet too.
    var hasUnread: Bool {
        var unread = filter
        unread.unreadOnly = true
        return engine.unreadCount > 0 && !engine.history.page(unread, limit: 1).isEmpty
    }

    func loadMore() {
        guard hasMore, let last = messages.last else { return }
        let next = engine.history.page(filter, before: last, limit: Self.page)
        hasMore = next.count == Self.page
        messages += next
    }

    /// Opening a message reads it, as its popup does.
    func toggle(_ m: Message) {
        cursor = m.id
        open = open == m.id ? nil : m.id
        if open == m.id, !m.read { engine.markRead(m) }
        reload()  // read now; and one that was only kept because it was open goes
    }

    func move(_ step: Int) {
        guard !messages.isEmpty else { return }
        let at = messages.firstIndex { $0.id == cursor }
        let next = at.map { min(max($0 + step, 0), messages.count - 1) } ?? 0
        cursor = messages[next].id
        if next == messages.count - 1 { loadMore() }
    }

    func state(_ m: Message) -> PopupState {
        if let state = states[m.id] { return state }
        let state = PopupState(PopupContent.forMessage(model.request(for: m)), style: .hairline)
        state.expanded = true  // the whole message
        states[m.id] = state
        return state
    }

    /// The messages by day, newest first.
    static func days(_ messages: [Message], now: Date = Date(), calendar: Calendar = .current) -> [(title: String, messages: [Message])] {
        var out: [(title: String, messages: [Message])] = []
        var day: Date?
        for m in messages {
            let start = calendar.startOfDay(for: m.date)
            if start != day { out.append((title(start, now: now, calendar: calendar), [])); day = start }
            out[out.count - 1].messages.append(m)
        }
        return out
    }

    private static func title(_ day: Date, now: Date, calendar: Calendar) -> String {
        let today = calendar.startOfDay(for: now)
        if day == today { return "Today" }
        if day == calendar.date(byAdding: .day, value: -1, to: today) { return "Yesterday" }
        let sameYear = calendar.isDate(day, equalTo: now, toGranularity: .year)
        return day.formatted(sameYear ? .dateTime.weekday(.wide).day().month(.wide) : .dateTime.day().month(.wide).year())
    }

    /// "unread messages from Home server with “disk”": what an empty list, and Mark All Read, are about.
    static func words(_ filter: HistoryFilter, topic: String?) -> String {
        ((filter.unreadOnly ? "unread messages" : "messages") + (topic.map { " from \($0)" } ?? "") + (filter.text.isEmpty ? "" : " with “\(filter.text)”"))
    }
}

/// The bell's panel: how things are, the filters, the messages by day, and the ways out.
struct RecentPanelView: View {
    static let size = CGSize(width: 430, height: 660)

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
        .onChange(of: engine.recent) { list.reload() }
        .onChange(of: engine.unread) { list.reload() }
    }

    // MARK: header

    private var header: some View {
        let unread = engine.unread
        func count(_ priorities: ClosedRange<Int>) -> Int { unread.filter { priorities.contains($0.priority) }.reduce(0) { $0 + $1.count } }
        let counts = [PDCount(.fix, count(5...5), words: "urgent"), PDCount(.turn, count(4...4), words: "high"), PDCount(.news, count(0...3), words: "other")]
        let all = engine.unreadCount
        return PDHeader(all > 0 ? "\(all) unread message\(all == 1 ? "" : "s")" : engine.recent.isEmpty ? "No messages yet" : "All read",
                        counts: counts, tip: counts.filter { $0.count > 0 }.map { "\($0.count) \($0.words)" }.joined(separator: " · "),
                        status: PDStatus(status.problem == .settings ? "Not connected" : status.text, problem: status.problem != nil, tip: "Reconnect now (⌘R)"),
                        scroll: scroll, refresh: { engine.reconnectAll() }) {
            Text(verbatim: "NtfyBar").font(PDType.heading).foregroundStyle(theme.accent)
        } more: {
            PDMenuButton { StatusItem.makeMenu(list.model) } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 16, weight: .semibold)).foregroundStyle(theme.accent).accessibilityLabel("More")
            }
            .pdTip("More: Pause Notifications, Settings, Quit")
        }
    }

    // MARK: banners and filters

    private var bar: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let paused = StatusSummary.paused(config: engine.config, now: Date()) {
                PDBanner("\(paused). Messages still come in here.", symbol: "bell.slash.fill", role: .waiting) {
                    Button("Resume") { list.model.pause(until: nil) }.pdButton(tip: "Show notifications and popups again")
                }
            }
            switch status.problem {
            case .settings:
                PDBanner(status.text) {
                    Button("Open Settings") { SettingsWindow.show(.servers) }.pdButton(tip: "Settings › Servers")
                }
            case .reconnecting:
                PDBanner("Connection lost. New messages come in once it is back.", symbol: "wifi.slash") {
                    Button("Try Now") { engine.reconnectAll() }.pdButton(tip: "Reconnect now (⌘R)")
                }
            case nil: EmptyView()
            }
            HStack(spacing: PDSpace.gap) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(theme.secondaryInk).accessibilityHidden(true)
                TextField("Search titles and messages", text: $list.filter.text).textFieldStyle(.plain).font(PDType.font(13)).focused($focus, equals: .search)
                    .onKeyPress(keys: [.downArrow, .return]) { _ in
                        focus = .list
                        list.move(0)
                        return .handled
                    }
                if !list.filter.text.isEmpty {
                    Button { list.filter.text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(theme.secondaryInk) }
                        .buttonStyle(.plain).pdTip("Clear the search").accessibilityLabel("Clear the search")
                }
            }
            .padding(.horizontal, 9).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: PDRadius.chip, style: .continuous).fill(theme.soft))
            .overlay(RoundedRectangle(cornerRadius: PDRadius.chip, style: .continuous).strokeBorder(focus == .search ? theme.accent : theme.stroke))
            HStack(spacing: PDSpace.gap) {
                let shown = engine.unread.filter { list.filter.topicId == nil || $0.topicId == list.filter.topicId }.reduce(0) { $0 + $1.count }
                chip("All", chosen: !list.filter.unreadOnly, tip: "Show read and unread messages") { list.filter.unreadOnly = false }
                chip("Unread", count: shown, chosen: list.filter.unreadOnly, tip: "Show unread messages only") { list.filter.unreadOnly = true }
                Spacer(minLength: 4)
                PDMenuButton(menu: topicMenu) { PDChip(Self.short(topicName ?? "All Topics"), chosen: topicName != nil, chevron: true) }
                    .pdTip("Show one topic, or all").accessibilityLabel("Topic").accessibilityValue(topicName ?? "All Topics")
            }
        }
        .padding(.horizontal, PDSpace.edge).padding(.vertical, 9)
    }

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
        add("All Topics", nil, unread: engine.unreadCount)
        menu.addItem(.separator())
        for topic in engine.config.topics {
            add(topic.displayLabel, topic.id, unread: engine.unread.filter { $0.topicId == topic.id }.reduce(0) { $0 + $1.count })
        }
        return menu
    }

    // MARK: list

    private var content: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: PDSpace.gap) {
                    if list.messages.isEmpty { empty }
                    ForEach(RecentList.days(list.messages), id: \.title) { day in
                        PDHeading(day.title)
                        ForEach(day.messages) { m in
                            RecentRow(message: m, label: list.model.label(for: m.topicId), state: list.state(m), isOpen: list.open == m.id,
                                      perform: list.model.performer.handle, markRead: { engine.markRead(m) }) { toggle(m) }
                                .pdSelected(focus == .list && list.cursor == m.id)
                                .id(m.id)
                                .onAppear { if m.id == list.messages.last?.id { list.loadMore() } }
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
                guard let m = current, press.key == .space || (press.key == .rightArrow) != (list.open == m.id) else { return .ignored }
                toggle(m)
                return .handled
            }
            .onKeyPress(.return, phases: .down) { _ in
                guard let m = current else { return .ignored }
                // Its link, else the row. Never a button the sender made up (`PopupContent.forMessage`).
                let state = list.state(m)
                if let link = state.content.buttons.first(where: { $0.id == "open" }) { list.model.performer.handle(link, in: state) } else { toggle(m) }
                return .handled
            }
            .onChange(of: list.filter) { proxy.scrollTo("top", anchor: .top) }
            .onAppear { focus = .list }
        }
    }

    private var current: Message? { list.messages.first { $0.id == list.cursor } }
    private func toggle(_ m: Message) { withAnimation(PDMotion.open(reduceMotion)) { list.toggle(m) } }

    @ViewBuilder private var empty: some View {
        if list.filter != HistoryFilter() {
            PDEmpty("Nothing to show", text: "The filter shows only \(RecentList.words(list.filter, topic: topicName)).", icon: "line.3.horizontal.decrease", role: .quiet) {
                Button("Show All Messages") { list.filter = HistoryFilter() }.pdButton(.filled, tip: "Clear the filter and the search")
            }
        } else if engine.config.topics.isEmpty {
            PDEmpty("No topics yet", text: "Add the ntfy topics you want to follow.", icon: "bell.badge", role: .news) {
                Button("Add a Topic") { SettingsWindow.show(.topics) }.pdButton(.filled, tip: "Settings › Topics")
            }
        } else {
            PDEmpty("No messages yet", text: "Messages from your topics will show up here.", icon: "tray", role: .news)
        }
    }

    // MARK: footer

    private var footer: some View {
        HStack(spacing: PDSpace.gap) {
            Button("History") { HistoryWindow.show(model: list.model) }.pdButton(tip: "Open the window with every message")
            Button("Publish") { PublishWindow.show(model: list.model) }.pdButton(tip: "Send a message to a topic")
            Button("Settings") { SettingsWindow.show() }.pdButton(tip: "Open Settings (⌘,)").keyboardShortcut(",")
            Spacer(minLength: 4)
            Button("Mark All Read") { engine.markRead(matching: list.filter) }
                .pdButton(tip: list.filter == HistoryFilter() ? "Mark every message read" : "Mark all \(RecentList.words(HistoryFilter(topicId: list.filter.topicId, unreadOnly: true, text: list.filter.text), topic: topicName)) read")
                .disabled(!list.hasUnread)
        }
        .padding(.horizontal, PDSpace.edge).padding(.vertical, 9)
        .overlay(alignment: .top) { Rectangle().fill(theme.stroke).frame(height: 1) }
    }
}

/// One message on its card: History's row, its first button and Mark Read; opened, all of it as its popup has it.
struct RecentRow: View {
    let message: Message
    let label: String
    @ObservedObject var state: PopupState
    let isOpen: Bool
    let perform: PopupPanel.Perform
    let markRead: () -> Void
    let toggle: () -> Void

    var body: some View {
        let popup = PopupView(state: state, perform: perform)
        let row = HistoryRow(message: message, label: label, inPanel: true, isOpen: isOpen)
        let actions = popup.card(state).actions.filter { !$0.isDismiss }, main = isOpen ? nil : actions.first { $0.prominent } ?? actions.first
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: PDSpace.gap) {
                row.contentShape(Rectangle()).onTapGesture(perform: toggle)
                    .accessibilityElement(children: .ignore).accessibilityLabel(row.spoken)
                    .accessibilityAddTraits(.isButton).accessibilityValue(isOpen ? "Expanded" : "Collapsed").accessibilityAction { toggle() }
                if let main {
                    Button(action: main.perform) {
                        if let image = main.systemImage { Label(main.label, systemImage: image) } else { Text(main.label) }
                    }
                    .pdButton(.tinted, small: true, tip: main.help).accessibilityLabel(main.accessibilityLabel ?? main.label).fixedSize()
                }
                if !message.read { PDDismissButton(PDDismiss("Mark Read", tip: "Mark this message read", run: markRead)) }
            }
            if isOpen { popup.bare.padding(.leading, 38).padding(.bottom, 8) }  // level with the words
        }
        .padding(.horizontal, PDSpace.inner).padding(.vertical, 3)
        .pdCard()
    }
}

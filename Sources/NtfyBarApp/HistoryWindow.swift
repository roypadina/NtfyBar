import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

@MainActor enum HistoryWindow {
    private static var window: NSWindow?

    /// The message a card's Open in History asks for; the view shows it and clears this.
    @Observable final class Target { var message: Message? }
    static let target = Target()

    static func show(model: AppModel, reveal: Message? = nil) {
        target.message = reveal
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: HistoryView(model: model)))
            w.title = localized("NtfyBar History")
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 640, height: 520))
            w.center()
            window = w
            // Release on close: a kept-alive window's view keeps reloading on every new message.
            Task { @MainActor in
                for await _ in NotificationCenter.default.notifications(named: NSWindow.willCloseNotification, object: w) { break }
                if window === w { window = nil }
            }
        }
        if let window { AccessoryWindows.shared.show(window) }
    }
}

struct HistoryView: View {
    @State var list: RecentList
    @State private var confirmClear = false
    /// The topic the question is about: the filter can change while it is open.
    @State private var clearTopic: UUID?
    @State private var clearFailed = false
    @State private var revealed: Message.ID?
    @FocusState private var focus: Field?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Field { case list, search }
    private var model: AppModel { list.model }
    private var engine: Engine { list.engine }

    init(model: AppModel) { _list = State(initialValue: RecentList(history: model)) }
    init(list: RecentList) { _list = State(initialValue: list) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Topic", selection: $list.filter.topicId) {
                    Text("All topics").tag(UUID?.none)
                    ForEach(engine.config.topics) { t in Text(t.localizedLabel).tag(Optional(t.id)) }
                }
                .frame(width: 220)
                TextField("Search", text: $list.filter.text, prompt: example(localized("Search"))).textFieldStyle(.roundedBorder)
                    .focused($focus, equals: .search)
                    .onKeyPress(keys: [.downArrow, .return]) { _ in
                        focus = .list
                        list.move(0)
                        return .handled
                    }
                Button("Mark All Read") { model.markRead(HistoryFilter()) }.pdButton(tip: localized("Nothing counts as unread any more")).disabled(engine.unreadCount == 0)
                Button("Clear…") { clearTopic = list.filter.topicId; confirmClear = true }.pdButton(tip: localized("Delete these messages from this Mac")).disabled(list.items.isEmpty)
            }
            .padding(10)
            Divider()
            if list.items.isEmpty {
                EmptyPane(icon: "tray", title: list.filter.text.isEmpty ? localized("No messages yet") : localized("No matches"),
                          text: list.filter.text.isEmpty ? localized("Messages from your topics will show up here.") : localized("Try a different search or topic."))
            } else {
                content
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let note = model.newHistoryNote {
                    Text("\(note.title). \(note.body)").font(PDType.meta).foregroundStyle(Theme.look.secondaryInk)
                        .textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let offer = model.undo.offer {
                    UndoBar(undo: model.undo, offer: offer, keys: focus != .search)
                } else if model.agentCopy.messageID != nil {
                    AgentCopyBar()
                }
            }
            .background(Theme.look.window)
        }
        .windowLook()
        .frame(minWidth: 560, minHeight: 400)
        .onAppear { reveal() }
        .onChange(of: HistoryWindow.target.message) { reveal() }
        .onChange(of: engine.config.topics) { list.topicsChanged() }
        .onChange(of: engine.historyChanges) { list.reload() }
        .onChange(of: model.notices.entries, initial: true) { list.refreshItems() }
        .onChange(of: PopupPanel.presentation.changes) { list.refreshActions() }
        .alert(clearTopic == nil ? "Clear all history?" : "Clear this topic's history?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) {
                let cleared = engine.clearHistory(topicId: clearTopic)
                list.reload()
                if !cleared { DispatchQueue.main.async { clearFailed = true } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if clearTopic == nil {
                Text("Messages and NtfyBar's notices are deleted from this Mac. This can't be undone.")
            } else {
                Text("Messages are deleted from this Mac. This can't be undone.")
            }
        }
        .alert("Couldn't clear the history", isPresented: $clearFailed) {}
    }

    private var content: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(list.items) { item in
                    row(item)
                        .listRowBackground((focus == .list && list.cursor == item.id) || revealed == item.id ? Theme.look.accentPale : Theme.look.window)
                        .listRowSeparatorTint(Theme.look.stroke)
                        .id(item.id)
                }
                if list.hasMore {
                    Button("Load More") { list.loadMore() }.pdButton(tip: localized("Show 200 older messages")).frame(maxWidth: .infinity)
                }
            }
            .listStyle(.inset)
            .focusable(interactions: .edit).focusEffectDisabled().focused($focus, equals: .list)
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                revealed = nil
                list.move(press.key == .upArrow ? -1 : 1)
                if let cursor = list.cursor { proxy.scrollTo(cursor) }
                return .handled
            }
            .onKeyPress(keys: [.space, .return]) { press in
                guard let item = list.current else { return .ignored }
                if press.key == .space || !list.openLink(item) { toggle(item) }
                return .handled
            }
            .onKeyPress(keys: ["\u{7F}", .delete, .deleteForward]) { press in
                guard let item = list.current, press.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return .ignored }
                withAnimation(PDMotion.open(reduceMotion)) { list.delete(item) }
                return .handled
            }
            .task {
                guard let revealed else { return }
                proxy.scrollTo(revealed, anchor: .center)
                focus = .list
            }
            .onChange(of: revealed) { if let revealed { proxy.scrollTo(revealed, anchor: .center) } }
        }
    }

    @ViewBuilder private func row(_ item: HistoryItem) -> some View {
        switch item {
        case .message(let message):
            let open = list.open == item.id
            let row = HistoryRow(message: message, label: model.label(for: message.topicId), senderName: engine.config.publish.title,
                                 isOpen: open, status: list.status(for: message))
            VStack(alignment: .leading, spacing: 0) {
                row.contentShape(Rectangle())
                    .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { click in
                        switch click {
                        case .first: model.showRecent(message, recordRead: true)
                        case .second: toggle(item)
                        }
                    })
                    .accessibilityElement(children: .ignore).accessibilityLabel(row.spoken)
                    .accessibilityAddTraits(.isButton).accessibilityValue(open ? "Expanded" : "Collapsed").accessibilityAction { toggle(item) }
                if open {
                    OpenMessageContent(popup: PopupView(state: list.state(message), perform: model.performer.handle),
                                       steps: list.steps[message.id] ?? []) { EmptyView() }
                        .padding(.leading, 38).padding(.bottom, 5)
                }
            }
            .overlay { RightClickMenu { list.menu(message) } }
        case .notice(let notice):
            OwnNoticeRow(notice: notice, list: list) { toggle(item) }
        }
    }

    private func toggle(_ item: HistoryItem) {
        focus = .list
        revealed = nil
        withAnimation(PDMotion.open(reduceMotion)) { list.toggle(item) }
    }

    /// Its topic alone, as far down as the message is.
    private func reveal() {
        guard let m = HistoryWindow.target.message else { return }
        HistoryWindow.target.message = nil
        list.filter = HistoryFilter(topicId: m.topicId)
        while !list.messages.contains(where: { $0.id == m.id }), list.hasMore { list.loadMore() }
        revealed = m.id
        list.cursor = m.id
    }
}

struct HistoryRow: View {
    let message: Message
    let label: String
    var senderName = ""
    /// In the bell's panel, under a day's heading: the time alone, and a title of two lines.
    var inPanel = false
    /// Opened there: the whole title, and the body is below.
    var isOpen = false
    /// Its topic's alerts are off.
    var muted = false
    var status: HistoryStatusLine?

    var rowTitle: String { Emoji.prefix(for: message.tags) + (message.displayTitle(senderName: senderName) ?? label) }
    private var when: String { message.date.formatted(date: inPanel ? .omitted : .abbreviated, time: .shortened) }
    private var bodyText: String {
        guard message.sent, message.title == senderName else { return message.body }
        return message.body.split(whereSeparator: \.isNewline).dropFirst().joined(separator: "\n")
    }

    private var words: Text {
        if message.ntfy.isMarkdown, let md = try? AttributedString(markdown: bodyText, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) { return Text(md) }
        return Text(verbatim: bodyText)
    }

    /// The row in one sentence, for VoiceOver.
    var spoken: String {
        [message.read ? "" : localized("Unread"), message.sent ? "" : localized("\(PopupContent.priorityInfo(message.priority).word) priority"),
         label, message.sent ? localized("sent from here") : "", rowTitle, bodyText, when, message.isCatchUp ? localized("while away") : "", muted ? localized("topic muted") : "", isOpen ? "" : status?.text ?? ""]
            .filter { !$0.isEmpty }.joined(separator: localized(", "))
    }

    var body: some View {
        let info = PopupContent.priorityInfo(message.priority)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: message.sent ? "paperplane.fill" : info.icon).font(.system(size: 13, weight: .bold))
                .foregroundStyle(message.sent ? Theme.look.secondaryInk : Theme.onSignal)
                .frame(width: 28, height: 28).background(Circle().fill(message.sent ? Theme.look.stroke : info.accent.level.signal))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(label).font(PDType.meta).foregroundStyle(Theme.look.secondaryInk)
                    if message.sent { Text("· sent from here").font(PDType.meta).foregroundStyle(Theme.look.secondaryInk) }
                    if muted { Image(systemName: "bell.slash.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.look.secondaryInk).accessibilityHidden(true) }
                    if message.isCatchUp { Text("· while away").font(PDType.meta).foregroundStyle(Theme.look.secondaryInk) }
                    Spacer()
                    Text(when).font(PDType.meta).foregroundStyle(Theme.look.secondaryInk)
                }
                let title = Text(rowTitle).font(PDType.font(14, message.read ? .regular : .bold)).foregroundStyle(Theme.look.ink)
                let words = words.font(PDType.font(13, .regular)).foregroundStyle(Theme.look.secondaryInk)
                if inPanel, !isOpen, !bodyText.isEmpty {
                    (title + Text(verbatim: "\n") + words).lineLimit(3)  // together, so a card stays as low with a long title
                } else {
                    title
                    if !bodyText.isEmpty, !isOpen { words.lineLimit(2) }
                }
                if !isOpen { status }
            }
            if !message.read {
                Circle().fill(Theme.look.accent).frame(width: 8, height: 8).padding(.top, 5).accessibilityLabel("Unread")
            }
        }
        .padding(.vertical, 5)
    }
}

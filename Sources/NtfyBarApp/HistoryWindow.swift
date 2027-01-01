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
            let w = NSWindow(contentViewController: NSHostingController(rootView: HistoryView(model: model, engine: model.engine)))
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
    let model: AppModel
    let engine: Engine
    @State private var topicFilter: UUID?
    @State private var search = ""
    @State private var limit = 200
    @State private var messages: [Message] = []
    @State private var confirmClear = false
    @State private var clearFailed = false
    @State private var revealed: Message.ID?

    private var scope: HistoryFilter { HistoryFilter(topicId: topicFilter, text: search).resolvingTopics(in: engine.config) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("Topic", selection: $topicFilter) {
                    Text("All topics").tag(UUID?.none)
                    ForEach(engine.config.topics) { t in Text(t.localizedLabel).tag(Optional(t.id)) }
                }
                .frame(width: 220)
                TextField("Search", text: $search, prompt: example(localized("Search"))).textFieldStyle(.roundedBorder)
                Button("Mark All Read") { model.markRead(HistoryFilter()) }.pdButton(tip: localized("Nothing counts as unread any more")).disabled(engine.unreadCount == 0)
                Button("Clear…") { confirmClear = true }.pdButton(tip: localized("Delete these messages from this Mac")).disabled(messages.isEmpty)
            }
            .padding(10)
            Divider()
            if messages.isEmpty {
                EmptyPane(icon: "tray", title: search.isEmpty ? localized("No messages yet") : localized("No matches"),
                           text: search.isEmpty ? localized("Messages from your topics will show up here.") : localized("Try a different search or topic."))
            } else {
                ScrollViewReader { proxy in
                List {
                    ForEach(messages) { m in
                        let row = HistoryRow(message: m, label: model.label(for: m.topicId), senderName: engine.config.publish.title)
                        row
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(row.spoken)
                            .contentShape(Rectangle())
                            .listRowBackground(revealed == m.id ? Theme.look.accentPale : Theme.look.window).listRowSeparatorTint(Theme.look.stroke)
                            .onTapGesture(count: 2) { model.showRecent(m, recordRead: true) }
                            .overlay {
                                RightClickMenu {
                                    MessageMenu.make(m, model: model, list: scope, inPanel: false,
                                                     copy: { model.performer.copy(AppModel.copyText(m), for: m) }, delete: { model.delete(m) })
                                }
                            }
                            .id(m.id)
                    }
                    if messages.count >= limit {
                        Button("Load More") { limit += 200; reload() }.pdButton(tip: localized("Show 200 older messages")).frame(maxWidth: .infinity)
                    }
                }
                .listStyle(.inset)
                .onAppear { if let revealed { proxy.scrollTo(revealed, anchor: .center) } }
                .onChange(of: revealed) { if let revealed { proxy.scrollTo(revealed, anchor: .center) } }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let note = model.newHistoryNote {
                    Text("\(note.title). \(note.body)").font(PDType.meta).foregroundStyle(Theme.look.secondaryInk)
                        .textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let offer = model.undo.offer {
                    UndoBar(undo: model.undo, offer: offer)
                } else if model.agentCopy.messageID != nil {
                    AgentCopyBar()
                }
            }
            .background(Theme.look.window)
        }
        .windowLook()
        .frame(minWidth: 560, minHeight: 400)
        .onAppear { reload(); reveal() }
        .onChange(of: HistoryWindow.target.message) { reveal() }
        .onChange(of: topicFilter) { _, _ in reload() }
        .onChange(of: search) { _, _ in reload() }
        .onChange(of: engine.config.topics.map(\.localizedLabel)) { if !search.isEmpty { reload() } }
        .onChange(of: engine.historyChanges) { _, _ in reload() }
        .alert(topicFilter == nil ? "Clear all history?" : "Clear this topic's history?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) {
                let cleared = engine.clearHistory(topicId: topicFilter)
                reload()
                if !cleared { DispatchQueue.main.async { clearFailed = true } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Messages are deleted from this Mac. This can't be undone.")
        }
        .alert("Couldn't clear the history", isPresented: $clearFailed) {}
    }

    /// Its topic alone, as far down as the message is.
    private func reveal() {
        guard let m = HistoryWindow.target.message else { return }
        HistoryWindow.target.message = nil
        (topicFilter, search, limit) = (m.topicId, "", 200)
        reload()
        while !messages.contains(where: { $0.id == m.id }), messages.count >= limit { limit += 200; reload() }
        revealed = m.id
    }

    private func reload() {
        if !search.isEmpty {
            messages = engine.history.page(scope, limit: limit)
        } else if let topicFilter {
            messages = engine.history.recent(topicId: topicFilter, limit: limit)
        } else {
            messages = engine.history.recent(limit: limit)
        }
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
         label, message.sent ? localized("sent from here") : "", rowTitle, bodyText, when, message.isCatchUp ? localized("while away") : "", muted ? localized("topic muted") : ""]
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
            }
            if !message.read {
                Circle().fill(Theme.look.accent).frame(width: 8, height: 8).padding(.top, 5).accessibilityLabel("Unread")
            }
        }
        .padding(.vertical, 5)
    }
}

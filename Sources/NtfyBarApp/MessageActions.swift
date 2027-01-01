import AppKit
import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

/// The last thing that can be taken back, for ten seconds: the bell's panel and the History window show it (`UndoBar`).
@MainActor @Observable
final class UndoOffer {
    struct Offer { let text: String, tip: String, run: () -> Void }

    private(set) var offer: Offer?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored var seconds = 10.0

    func show(_ text: String, tip: String, run: @escaping () -> Void) {
        offer = Offer(text: text, tip: tip, run: run)
        AccessibilityNotification.Announcement(localized("\(text). Undo is available")).post()
        timer?.cancel()
        timer = Task { [weak self, seconds] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.offer = nil }
        }
    }

    func undo() {
        let run = offer?.run
        cancel()
        run?()
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        offer = nil
    }
}

@MainActor @Observable
final class AgentCopyNotice {
    static var label: String { localized("Copy for Agent") }
    static var copied: String { localized("Copied") }
    static var tip: String { localized("Copy a prompt for an agent session that is already running") }
    static var done: String { localized("Copied. Paste it into an agent's session.") }

    private(set) var messageID: String?
    @ObservationIgnored private var timer: Task<Void, Never>?

    func show(_ message: Message) {
        messageID = message.id
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.messageID = nil }
        }
    }
}

extension AppModel {
    func agentCopyItem(for message: Message) -> NSMenuItem? {
        guard !message.sent else { return nil }
        let copied = agentCopy.messageID == message.id
        let item = ClosureMenuItem(title: copied ? AgentCopyNotice.copied : AgentCopyNotice.label) { [weak self] in
            guard let self, performer.copyForAgent(message, label: label(for: message.topicId)) else { return }
            agentCopy.show(message)
        }
        item.image = NSImage(systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: nil)
        item.toolTip = AgentCopyNotice.tip
        return item
    }

    /// Every bulk Mark Read goes through here, so each one can be undone.
    func markRead(_ filter: HistoryFilter, times: Range<Int64>? = nil, olderThan: Message? = nil) {
        let rows = engine.markRead(matching: filter, times: times, olderThan: olderThan)
        guard !rows.isEmpty else { return }
        undo.show(localized("Marked \(rows.count) read"), tip: localized("Undo makes them unread again")) { [engine] in engine.markUnread(rows: rows) }
    }

    func setRead(_ m: Message, _ read: Bool) {
        guard let stored = engine.history.message(topicId: m.topicId, id: m.ntfy.id), stored.read != read else { return }
        if read { engine.markRead(stored) } else { engine.markUnread(stored) }
        if engine.history.message(topicId: m.topicId, id: m.ntfy.id)?.read == read {
            record(.acted, code: read ? "read" : "unread", for: m)
        }
    }

    func delete(_ m: Message) {
        guard let stored = engine.history.message(topicId: m.topicId, id: m.ntfy.id),
              let deleted = engine.delete(stored) else { return }
        undo.show(localized("Deleted: \(m.titleOrBody)"), tip: localized("Deleted from this Mac, not from the server")) { [engine] in engine.restore(deleted) }
    }

    /// Its text, else its title: what Copy takes.
    static func copyText(_ m: Message) -> String { m.body.isEmpty ? m.title ?? "" : m.body }
}

extension Message {
    var titleOrBody: String { title?.isEmpty == false ? title! : body.replacingOccurrences(of: "\n", with: " ") }

    func displayTitle(senderName: String) -> String? {
        if sent, title == senderName {
            return body.split(whereSeparator: \.isNewline).first.map(String.init) ?? ntfy.attachment?.name
        }
        return title.flatMap { $0.isEmpty ? nil : $0 }
    }
}

extension HistoryFilter {
    func resolvingTopics(in config: Config) -> HistoryFilter {
        var filter = self
        filter.matchingTopicIds = text.isEmpty ? [] : Set(config.topics.filter { $0.localizedLabel.localizedCaseInsensitiveContains(text) }.map(\.id))
        return filter
    }
}

/// When a topic's alerts come back.
enum MuteTime: CaseIterable {
    case hour, tomorrow, always

    /// Tomorrow is the morning, not midnight.
    func until(_ now: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .hour: now.addingTimeInterval(3600)
        case .tomorrow:
            calendar.date(byAdding: .day, value: 1, to: now).flatMap { calendar.date(bySettingHour: 8, minute: 0, second: 0, of: $0) } ?? now.addingTimeInterval(86_400)
        case .always: .distantFuture
        }
    }

    func title(_ now: Date) -> String {
        switch self {
        case .hour: localized("For 1 Hour")
        case .tomorrow: localized("Until Tomorrow, \(until(now).formatted(date: .omitted, time: .shortened))")
        case .always: localized("Until I Turn It Back On")
        }
    }

    /// "until 14:30", "until Sunday 8:00", "until you turn it back on".
    static func words(_ until: Date, now: Date) -> String {
        if until == .distantFuture { return localized("until you turn it back on") }
        let time = until.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDate(until, inSameDayAs: now) { return localized("until \(time)") }
        return localized("until \(until.formatted(.dateTime.weekday(.wide))) \(time)")
    }
}

/// A message's menu: the panel's … button and right click, and the right click in History.
@MainActor
enum MessageMenu {
    /// `list`: what the list around it shows, for Mark Older as Read. `inPanel`: with the panel's keys, and the way to History.
    static func make(_ m: Message, model: AppModel, list: HistoryFilter, inPanel: Bool, copy: @escaping () -> Void, delete: @escaping () -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, key: String = "", enabled: Bool = true, to target: NSMenu? = nil, run: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, key: inPanel ? key : "", run: run)
            item.keyEquivalentModifierMask = []
            item.isEnabled = enabled
            (target ?? menu).addItem(item)
        }
        let now = Date(), link = SafeOpen.url(m.ntfy.click)
        if let link {
            add(localized("Open Link")) {
                model.performer.open(link.absoluteString, for: m)
                model.engine.markRead(m)
            }
        }
        add(localized("Copy Message"), key: "c", run: copy)
        if let title = m.title, !title.isEmpty { add(localized("Copy Title")) { model.performer.copy(title, for: m) } }
        if let link { add(localized("Copy Link")) { model.performer.copy(link.absoluteString, for: m) } }
        if let item = model.agentCopyItem(for: m) { menu.addItem(item) }
        menu.addItem(.separator())
        if !m.sent { add(m.read ? localized("Mark Unread") : localized("Mark Read"), key: "r") { model.setRead(m, !m.read) } }
        add(localized("Mark Older as Read"), enabled: model.engine.history.unreadCount(matching: list, olderThan: m) > 0) { model.markRead(list, olderThan: m) }
        menu.addItem(.separator())
        add(localized("Show Its Popup Again")) {
            StatusItem.shared.closePopover()
            model.showRecent(m)
        }
        if inPanel { add(localized("Open in History")) { HistoryWindow.show(model: model, reveal: m) } }
        if let topic = model.engine.config.topic(m.topicId) {
            if topic.isMuted(at: now), let until = topic.mutedUntil {
                add(localized("Unmute This Topic (muted \(MuteTime.words(until, now: now)))")) { model.engine.mute(topic.id, until: nil) }
            } else {
                let mute = NSMenuItem(title: localized("Mute This Topic"), action: nil, keyEquivalent: ""), times = NSMenu()
                times.autoenablesItems = false
                for time in MuteTime.allCases { add(time.title(now), to: times) { model.engine.mute(topic.id, until: time.until(Date())) } }
                mute.submenu = times
                menu.addItem(mute)
            }
        }
        menu.addItem(.separator())
        add(localized("Delete from History"), key: "\u{8}", run: delete)
        return menu
    }
}

/// A right click or Control-click opens an AppKit menu; every other click goes through to what is below.
struct RightClickMenu: NSViewRepresentable {
    let menu: () -> NSMenu

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.make = menu }

    final class Catcher: NSView {
        var make: (() -> NSMenu)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) else { return nil }
            return super.hitTest(point)
        }

        override func menu(for event: NSEvent) -> NSMenu? { make?() }
    }
}

struct AgentCopyBar: View {
    var body: some View {
        PDDone(AgentCopyNotice.done)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PDSpace.edge).padding(.vertical, 9)
            .overlay(alignment: .top) { Rectangle().fill(Theme.look.stroke).frame(height: 1) }
    }
}

/// "Marked 12 read", with Undo.
struct UndoBar: View {
    let undo: UndoOffer
    let offer: UndoOffer.Offer
    /// ⌘Z belongs to a text field while the user types in it.
    var keys = true

    var body: some View {
        PDUndo(offer.text, tip: offer.tip) { undo.undo() }
            .background { if keys { Button("Undo") { undo.undo() }.keyboardShortcut("z").opacity(0).accessibilityHidden(true) } }
            .padding(.horizontal, PDSpace.edge).padding(.vertical, 9)
            .overlay(alignment: .top) { Rectangle().fill(Theme.look.stroke).frame(height: 1) }
    }
}

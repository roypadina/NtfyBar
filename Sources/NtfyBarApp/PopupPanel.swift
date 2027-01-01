import AppKit
import Combine
import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

/// The popup kit's shape enum (PopupStyles.swift) is the one stored in the config.
typealias PopupShape = AlertStyle

/// A borderless nonactivating NSPanel can never become key by default. Overriding canBecomeKey lets a click make it
/// key WITHOUT calling makeKey ourselves — no focus stealing. Key holds a compact popup open. The popup has no
/// keyboard shortcuts (Roy): the menu bar menu (Recent, History…, Dismiss All Popups) is the keyboard path.
private final class KeyablePanel: PopupMovePanel {
    override var canBecomeKey: Bool { true }
}

@MainActor @Observable
final class PopupSnoozes {
    private struct Pending { let token: UUID, until: Date, message: String }
    /// By card: a message can have two, its own and a plugin's.
    private var pending: [String: Pending] = [:]
    func until(message: String) -> Date? { pending.values.filter { $0.message == message }.map(\.until).max() }
    func cancel(message: String) { pending = pending.filter { $0.value.message != message } }
    @ObservationIgnored var wait: (Int) async -> Void = { seconds in try? await Task.sleep(for: .seconds(seconds)) }

    func contains(_ key: String) -> Bool { pending[key] != nil }

    func allowsPopup(_ key: String, reopening: Bool) -> Bool {
        if reopening { pending.removeValue(forKey: key) }
        return !contains(key)
    }

    @discardableResult
    func snooze(_ key: String, message: String? = nil, seconds: Int, ifEligible: @escaping () -> Bool, notBack: @escaping () -> Void = {},
                show: @escaping () -> Void) -> NoticeStep {
        let token = UUID(), at = Date(), until = at.addingTimeInterval(Double(seconds))
        pending[key] = Pending(token: token, until: until, message: message ?? key)
        Task { [weak self] in
            guard let self else { return }
            await wait(seconds)
            guard pending[key]?.token == token else { return }
            pending.removeValue(forKey: key)
            if ifEligible() { show() } else { notBack() }
        }
        return NoticeStep(at: at, what: .snoozed, who: .you, until: until)
    }

    @discardableResult
    func retry(ifEligible: @escaping () -> Bool, notBack: @escaping () -> Void = {}, show: @escaping () -> Void) -> Task<Void, Never> {
        Task {
            await wait(30)
            if ifEligible() { show() } else { notBack() }
        }
    }
}

/// One message in a popup: Hairline, Capsule and Island panels hold one, a Thread panel one per bubble, a group block one
/// per row or bubble. Buttons act on it.
@MainActor
final class PopupState: ObservableObject {
    @Published var content: PopupContent
    @Published var picture: CGImage?
    /// Resolved once at show time; in-place updates (flood count, plugin reply) keep it.
    // shortcut: a Settings change applies to the next popup, not to open ones.
    let style: AlertStyle
    @Published var expanded = false  // "Show more" on a long body
    @Published var flashed: String?  // button id that just succeeded (Copied ✓ / Done ✓)
    @Published var failed: String?
    /// Its own timeout (a row, or a lone popup); Thread messages share the feed's.
    var timer: Task<Void, Never>?
    var snooze: ((Int) -> Void)?
    var copyForAgent: (() -> Bool)?
    var openLink: ((URL) -> Void)?
    var isListRow = false
    @Published var agentCopied = false
    private var agentCopyTimer: Task<Void, Never>?

    func agentCopy() {
        guard copyForAgent?() == true else { return }
        agentCopied = true
        agentCopyTimer?.cancel()
        agentCopyTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.agentCopied = false }
        }
    }

    init(_ content: PopupContent, style: AlertStyle? = nil) {
        self.content = content
        self.style = style ?? content.urgency.defaultStyle
    }
}

/// One panel: every message on screen (oldest first) and the panel-wide state.
@MainActor
final class PopupFeed: ObservableObject {
    @Published var items: [PopupState] { didSet { watch() } }
    @Published var dragging = false
    @Published var hovering = false  // pointer over the drawn shape (0.3 s exit delay); every timeout pauses on it
    @Published var isKey = false     // clicked into: holds a compact popup open
    @Published var attached = false  // a lone Island at the menu bar
    /// Block rows open by a click, and rows opened for the user (urgent, the only row). See `PopupBlock.toggled`.
    @Published var clicked: Set<String> = []
    @Published var auto: Set<String> = []
    var alwaysExpanded = false
    /// A row ✕ was used while several were up: the rest of this group, the last row too, is triage, never a Ko-fi moment.
    var triaged = false
    /// Open card height, set by the panel after measuring; the block's cap, set by the panel from the room below its top.
    var cardHeight: CGFloat = 0
    var maxHeight: CGFloat = .infinity
    let move = PopupMove()
    var threadTimer: Task<Void, Never>?
    var raise: () -> Void = {}
    var observers: [NSObjectProtocol] = []
    private var watching: [AnyCancellable] = []

    init(_ items: [PopupState]) {
        self.items = []
        for item in items { add(item) }
    }

    /// What the panel draws.
    enum Mode: Equatable { case single(AlertStyle), thread, block }

    /// Only Thread messages: the Thread. One other message: its own style. Anything more: one block.
    var mode: Mode {
        if items.allSatisfy({ $0.style == .thread }) { return .thread }
        return items.count == 1 ? .single(items[0].style) : .block
    }

    /// The shape the panel's frame follows: the lone popup's; Thread and block are full cards.
    var style: AlertStyle { if case let .single(s) = mode { s } else { .thread } }

    var lead: PopupState { items[items.count - 1] }
    var rows: [PopupState] { items.filter { $0.style != .thread } }

    /// Joins the panel. An urgent row starts open, and so does the only row; once there are two, only urgent ones stay
    /// open for the user (arrivals never close what a click opened).
    func add(_ state: PopupState) {
        if items.count <= 1 { triaged = false }  // a fresh group starts calm
        items.append(state)
        guard state.style != .thread else { return }
        let rows = rows
        if rows.count == 1 {
            auto.insert(state.content.key)
        } else {
            auto = auto.filter { key in rows.contains { $0.content.key == key && $0.content.urgency == .urgent } }
            if state.content.urgency == .urgent { auto.insert(state.content.key) }
        }
    }

    func remove(_ state: PopupState) {
        items.removeAll { $0 === state }
        clicked.remove(state.content.key)
        auto.remove(state.content.key)
        if rows.count == 1, let only = rows.first { auto.insert(only.content.key) }  // the only row is open
    }

    func toggle(_ key: String) { (clicked, auto) = PopupBlock.toggled(key, clicked: clicked, auto: auto) }

    /// Clicked into, or failed: a compact popup shows its full card.
    var pinnedOpen: Bool { isKey || items.contains { $0.failed != nil } }
    var isOpen: Bool { style.collapsed == nil || hovering || dragging || pinnedOpen || lead.flashed != nil }

    /// A message's own change (Copied ✓, plugin reply) redraws the panel.
    private func watch() {
        watching = items.map { $0.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() } }
    }
}

/// Floating, non-activating popups (MeetAlert AlertPanel mechanics): shown with orderFrontRegardless (never steals
/// focus), closed with `contentView = nil; close()` (orderOut leaks hosting views). ONE panel for every topic (placed by
/// the first message's position): a second message joins it, so the panel turns into a group block. A panel keeps its screen and its top edge for life and
/// only grows or shrinks downward: nothing ever moves another window (Roy, 2026-12-10).
@MainActor
enum PopupPanel {
    typealias Perform = (PopupContent.Button, PopupState) -> Void

    private struct Entry {
        let column: PopupSettings.Position
        let isPreview: Bool
        let panel: PopupMovePanel
        let feed: PopupFeed
        let floats: PDFloatPanels  // tooltips: the panel is rarely key, where the system shows none
        let screenNumber: NSNumber?
        // The initial distance from the menu bar also keeps a sample clear of the existing panel.
        let topOffset: CGFloat
        let atMenuBar: Bool
    }

    private static var active: [Entry] = []
    private static let screenKey = NSDeviceDescriptionKey("NSScreenNumber")
    static let snoozes = PopupSnoozes()
    private static let gap: CGFloat = 10
    private static let margin: CGFloat = 12
    private static let previewKey = "preview"
    private(set) static var lastPreview: PopupUrgency = .normal
    /// Set by the app: "+N more" opens History; the group setting.
    static var openHistory: () -> Void = {}
    static var onStep: (PopupContent, NoticeStep) -> Void = { _, _ in }
    static var onNotBack: (PopupContent) -> Void = { _ in }
    static var orderFront: (NSPanel) -> Void = { $0.orderFrontRegardless() }
    static var screenForPopup: () -> NSScreen? = { screenUnderMouse() }

    @Observable final class Presentation { fileprivate(set) var changes = 0 }
    static let presentation = Presentation()

    private static func emit(_ step: NoticeStep, for content: PopupContent) {
        if content.key != previewKey { onStep(content, step) }
    }

    private static func messageKey(_ content: PopupContent) -> String {
        if let topic = content.topicId, let id = content.messageId { return "\(topic.uuidString)/\(id)" }
        return content.key
    }

    static func snoozedUntil(topicId: UUID, messageId: String) -> Date? {
        snoozes.until(message: "\(topicId.uuidString)/\(messageId)")
    }

    static func isShowing(topicId: UUID, messageId: String) -> Bool {
        _ = presentation.changes
        return active.contains { $0.feed.items.contains { $0.content.topicId == topicId && $0.content.messageId == messageId } }
    }

    static func snooze(_ content: PopupContent, seconds: Int, ifEligible: @escaping () -> Bool,
                       closing state: PopupState? = nil, show: @escaping () -> Void) {
        let message = messageKey(content)
        if state == nil { snoozes.cancel(message: message) }  // from a list: the message as a whole, a new time replaces the old one
        let step = snoozes.snooze(content.key, message: message, seconds: seconds, ifEligible: ifEligible,
                                  notBack: { onNotBack(content) }, show: show)
        if let state {
            dismiss(state)
        } else {
            for entry in active {
                drop(entry.feed.items.filter { messageKey($0.content) == message }, from: entry.feed)
            }
        }
        emit(step, for: content)
    }

    static var groupRows: () -> GroupRows = { .clickToExpand }
    /// True while a Thread × or the block's Dismiss All (or a row ✕ in a group) dismisses: the Ko-fi card skips that moment.
    private(set) static var bulkClose = false
    static func closingAll(_ body: () -> Void) {
        let was = bulkClose  // re-entrant: a row ✕ inside Dismiss All
        bulkClose = true
        defer { bulkClose = was }
        body()
    }

    static var count: Int { active.count }
    static var isPreviewShowing: Bool { find(key: previewKey) != nil }

    /// Settings › Popup style: a made-up popup for `urgency` whose buttons only close it. Nothing opens, copies or sends;
    /// no sound, no announcement, no timeout. Its own panel, never grouped.
    static func showPreview(_ urgency: PopupUrgency, styles: [PopupUrgency: AlertStyle]) {
        dismiss(key: previewKey)
        lastPreview = urgency
        var content = PopupFixtures.content(urgency)
        content.key = previewKey
        content.timeoutSec = 0
        content.level = .floating
        content.position = .topCenter
        show(content, style: styles[urgency] ?? urgency.defaultStyle, announce: false) { _, state in dismiss(state) }
    }

    static func show(_ content: PopupContent, style: AlertStyle, announce: Bool = true, prepare: ((PopupState) -> Void)? = nil,
                     ifUnread: (() -> Bool)? = nil, canReplay: (() -> Bool)? = nil, reopening: Bool = false,
                     afterSnooze: Bool = false, perform: @escaping Perform) {
        guard snoozes.allowsPopup(content.key, reopening: reopening) else { return }
        let shown = NoticeStep(what: reopening || afterSnooze ? .shownAgain : .shown,
                               who: reopening ? .you : .app, code: reopening || afterSnooze ? nil : "popup")
        SupportPanel.interrupt()  // a Ko-fi card still open counts as "Ask me in 2 weeks"
        let existing = find(key: content.key)
        let state = existing?.1 ?? PopupState(content, style: style)
        let eligible = { ifUnread?() != false && canReplay?() != false }
        state.snooze = nil
        if let ifUnread, ifUnread() {
            state.snooze = { [weak state] seconds in
                guard let state, ifUnread() else { return }
                let content = state.content, style = state.style
                snooze(content, seconds: seconds, ifEligible: eligible, closing: state) {
                    show(content, style: style, prepare: prepare, ifUnread: ifUnread, canReplay: canReplay,
                         afterSnooze: true, perform: perform)
                }
            }
        }
        if let (i, _) = existing {
            let isNewNotice = content.noticeID != nil && content.noticeID != state.content.noticeID
            state.content = content  // e.g. flood counter, plugin reply; the style stays
            prepare?(state)
            restartTimer(state, in: active[i].feed)
            orderFront(active[i].panel)
            if reopening || afterSnooze || isNewNotice { emit(shown, for: content) }
            DispatchQueue.main.async { update(active.firstIndex { $0.feed.items.contains { $0 === state } }) }
            return
        }
        prepare?(state)
        let isPreview = content.key == previewKey
        // One panel for every topic (as the Thread always was): two popups never sit side by side or overlap.
        if !isPreview, let i = active.firstIndex(where: { !$0.isPreview }) {
            let feed = active[i].feed
            feed.alwaysExpanded = groupRows() == .alwaysExpanded
            feed.add(state)
            restartTimer(state, in: feed)
            orderFront(active[i].panel)
            presentation.changes += 1
            emit(shown, for: content)
            DispatchQueue.main.async { update(active.firstIndex { $0.feed === feed }) }  // after SwiftUI redraws it
            if announce { speak(content, of: feed) }
            return
        }
        if !isPreview { dismiss(key: previewKey) }  // a real popup arriving: the Settings sample goes, never covered
        // No screen (waking from sleep, displays not attached yet): retry instead of losing it.
        guard let screen = screenForPopup() else {
            snoozes.retry(ifEligible: { reopening || eligible() }, notBack: { if !isPreview { onNotBack(content) } }) {
                show(content, style: style, announce: announce, prepare: prepare, ifUnread: ifUnread,
                     canReplay: canReplay, reopening: reopening, afterSnooze: afterSnooze, perform: perform)
            }
            return
        }
        let feed = PopupFeed([state])
        feed.alwaysExpanded = groupRows() == .alwaysExpanded
        let panel = makePanel(style: style)
        let floats = PDFloatPanels(theme: Theme.look)
        feed.raise = { [weak panel] in if let panel { orderFront(panel) } }
        feed.observers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: panel, queue: .main) { [weak feed] note in
                MainActor.assumeIsolated { feed?.isKey = note.name == NSWindow.didBecomeKeyNotification }
            }
        }
        panel.contentView = NSHostingView(rootView: PopupView(feed: feed, perform: perform, relayout: { relayout() })
            .environment(\.pdFloats, floats.floats))
        let visible = screen.visibleFrame
        let menuBarBottom = min(visible.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        var column = content.position
        var top = style == .island ? menuBarBottom : visible.maxY - margin
        if isPreview, let taken = active.first(where: { !$0.isPreview && $0.column == column }) {
            // The preview takes the empty column, else a fixed spot under the panel there (never moved afterwards).
            let other = PopupSettings.Position.allCases.first { c in !active.contains { $0.column == c } }
            if let other { column = other } else { top = taken.panel.frame.minY - gap }
        }
        panel.popupMove = feed.move
        feed.move.attach(to: panel, card: { [weak feed] _ in card(feed?.style ?? style, open: feed?.isOpen ?? true) },
                         onDragChange: { [weak feed] dragging in
            guard let feed else { return }
            feed.dragging = dragging
            update(active.firstIndex { $0.feed === feed })
        })
        feed.observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                     object: nil, queue: .main) { [weak feed] _ in
            MainActor.assumeIsolated {
                guard let feed else { return }
                update(active.firstIndex { $0.feed === feed }, animated: false)
            }
        })
        let entry = Entry(column: column, isPreview: isPreview, panel: panel, feed: feed, floats: floats,
                          screenNumber: screen.deviceDescription[screenKey] as? NSNumber,
                          topOffset: menuBarBottom - top, atMenuBar: top == menuBarBottom)
        active.append(entry)
        update(active.count - 1, animated: false)
        let final = panel.frame
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = 0
        panel.setFrame(reduce ? final : final.offsetBy(dx: 0, dy: 14), display: false)
        orderFront(panel)
        if !isPreview { presentation.changes += 1 }
        emit(shown, for: content)
        floats.attach(panel)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduce ? 0.12 : 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(final, display: true)
        }
        restartTimer(state, in: feed)
        if announce { speak(content, of: feed) }
    }

    /// A Thread's timeout: 0 (stays) if any message stays, else the longest.
    static func timeout(_ seconds: [Int]) -> Int { seconds.contains(0) ? 0 : seconds.max() ?? 0 }

    /// The panel never takes VoiceOver focus (non-activating, app never active): speak it (A11Y-6), with the group's size.
    private static func speak(_ content: PopupContent, of feed: PopupFeed) {
        let text: String
        let count = feed.items.count, header = content.header, title = content.title
        switch (feed.mode == .block, content.priority.map { PopupContent.priorityInfo($0).word }) {
        case (true, let word?): text = localized("\(count) messages. \(word): \(header): \(title)")
        case (true, nil): text = localized("\(count) messages. \(header): \(title)")
        case (false, let word?): text = "\(word): \(header): \(title)"
        case (false, nil): text = "\(header): \(title)"
        }
        AccessibilityNotification.Announcement(text).post()
    }

    private static func find(key: String) -> (Int, PopupState)? {
        for (i, entry) in active.enumerated() {
            if let state = entry.feed.items.first(where: { $0.content.key == key }) { return (i, state) }
        }
        return nil
    }

    static func dismiss(key: String) {
        guard let (_, state) = find(key: key) else { return }
        dismiss(state)
    }

    /// One message: the panel keeps the others (a block of two turns back into the other one's own style).
    static func dismiss(_ state: PopupState, step: NoticeStep? = nil) {
        guard let i = active.firstIndex(where: { $0.feed.items.contains { $0 === state } }) else { return }
        drop([state], from: active[i].feed, step: step)
    }

    static func dismissAll(step: NoticeStep? = nil) {
        while let entry = active.first {
            close(at: 0, animated: false)
            if let step { for state in entry.feed.items { emit(step, for: state.content) } }
        }
    }

    private static func drop(_ states: [PopupState], from feed: PopupFeed, step: NoticeStep? = nil) {
        guard !states.isEmpty, let i = active.firstIndex(where: { $0.feed === feed }) else { return }
        defer {
            if let step {
                var timedOut: Set<String> = []
                for state in states where step.what != .timedOut || timedOut.insert(messageKey(state.content)).inserted {
                    emit(step, for: state.content)
                }
            }
        }
        // The last one leaving: close without emptying the feed (its view still draws `lead` while it fades).
        if feed.items.allSatisfy({ s in states.contains { $0 === s } }) { close(at: i); return }
        for s in states {
            s.timer?.cancel()
            feed.remove(s)
        }
        presentation.changes += 1
        if states.contains(where: { $0.style == .thread }), let left = feed.items.first(where: { $0.style == .thread }) {
            restartTimer(left, in: feed)  // a Thread restarts on each change
        }
        DispatchQueue.main.async { update(active.firstIndex { $0.feed === feed }) }
    }

    private static func makePanel(style: AlertStyle) -> PopupMovePanel {
        let panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: AlertStyle.width + 2 * style.inset, height: 120),
                                 styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false  // Swift owns it via `active`
        panel.isFloatingPanel = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hidesOnDeactivate = false
        return panel
    }

    /// Counts down only while the pointer is outside the panel; 0 = stays. A row (or a lone popup) has its own timer;
    /// Thread messages share one, restarted on each change, with their longest timeout.
    private static func restartTimer(_ state: PopupState, in feed: PopupFeed) {
        if state.style == .thread {
            feed.threadTimer?.cancel()
            let seconds = timeout(feed.items.filter { $0.style == .thread }.map(\.content.timeoutSec))
            feed.threadTimer = countdown(seconds, feed) { [weak feed] in
                guard let feed else { return }
                drop(feed.items.filter { $0.style == .thread }, from: feed, step: NoticeStep(what: .timedOut, who: .app))
            }
        } else {
            state.timer?.cancel()
            state.timer = countdown(state.content.timeoutSec, feed) { [weak feed, weak state] in
                guard let feed, let state else { return }
                drop([state], from: feed, step: NoticeStep(what: .timedOut, who: .app))
            }
        }
    }

    private static func countdown(_ seconds: Int, _ feed: PopupFeed, done: @escaping @MainActor () -> Void) -> Task<Void, Never>? {
        guard seconds > 0 else { return nil }
        return Task { @MainActor [weak feed] in
            var left = Double(seconds)
            while left > 0 {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
                guard let feed else { return }
                if !feed.hovering && !feed.move.isDragging { left -= 0.25 }
            }
            done()
        }
    }

    private static func close(at i: Int, animated: Bool = true) {
        let entry = active.remove(at: i)
        if !entry.isPreview { presentation.changes += 1 }
        entry.feed.threadTimer?.cancel()
        entry.feed.items.forEach { $0.timer?.cancel() }
        entry.feed.observers.forEach(NotificationCenter.default.removeObserver)
        let panel = entry.panel
        entry.feed.move.detach()
        entry.floats.detach(panel)
        let finish = {
            // close, not orderOut: a hidden panel keeps rendering forever (MeetAlert CPU leak)
            panel.contentView = nil
            panel.close()
        }
        guard animated else { finish(); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated { finish() }
        })
    }

    /// Resizes every panel in place (a body grew, a plugin replied). Tops and screens never change.
    static func relayout() {
        for i in active.indices { update(i) }
    }

    /// Fits panel `i` to its content: same top, same column; shadow, level and the Island's attachment follow the mode.
    private static func update(_ i: Int?, animated: Bool = true) {
        guard let i, active.indices.contains(i) else { return }
        let e = active[i]
        let feed = e.feed
        let style = feed.style
        guard let screen = NSScreen.screens.first(where: { $0.deviceDescription[screenKey] as? NSNumber == e.screenNumber })
                ?? screenUnderMouse() else { return }
        let visible = screen.visibleFrame
        let top = min(visible.maxY, screen.frame.maxY - screen.safeAreaInsets.top) - e.topOffset
        let card = card(style, open: feed.isOpen)
        feed.attached = style == .island && e.atMenuBar && !feed.move.hasPlacement
        feed.maxHeight = max(40, feed.move.roomBelow(top - visible.minY - margin, card: card, bottomMargin: margin))
        e.panel.hasShadow = style.inset == 0  // compact styles draw their own shadow inside the transparent inset
        // Over full-screen apps only while a message asks for it; back to floating when it leaves.
        if feed.items.contains(where: { $0.content.level == .overFullScreen }) {
            e.panel.level = .screenSaver
            e.panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        } else {
            e.panel.level = .floating
            e.panel.collectionBehavior = [.canJoinAllSpaces, .stationary]
        }
        if let view = e.panel.contentView {
            view.layoutSubtreeIfNeeded()
            feed.cardHeight = min(max(view.fittingSize.height - style.inset, 40), feed.maxHeight)
        }
        let frame = layout(column: e.column, style: style, cardHeight: feed.cardHeight, top: top, visible: visible,
                           move: feed.move, open: feed.isOpen)
        guard frame != e.panel.frame else { return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard animated, !reduce else { feed.move.setFrame(frame, on: e.panel); return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            feed.move.setFrame(frame, on: e.panel, animated: true)
        }
    }

    private static func screenUnderMouse() -> NSScreen? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(location) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    static func card(_ style: AlertStyle, open: Bool = true) -> PopupMove.Card {
        let width = open ? AlertStyle.width : style.collapsed?.width ?? AlertStyle.width
        return .init(width: width, leftInset: style.inset + (AlertStyle.width - width) / 2)
    }

    static func layout(column: PopupSettings.Position, style: AlertStyle, cardHeight: CGFloat, top: CGFloat,
                       visible: CGRect, move: PopupMove, open: Bool = true) -> CGRect {
        let fallback = frame(column: column, style: style, cardHeight: cardHeight, top: top, visible: visible)
        // The dragged display may have more room than the default column.
        let height = move.hasPlacement ? cardHeight + style.inset : fallback.height
        let fitted = CGRect(x: fallback.minX, y: top - height, width: fallback.width, height: height)
        return move.placed(fitted, card: card(style, open: open))
    }

    /// A panel's frame: hangs from `top` (it only grows downward), never below the visible frame, centred or at the right
    /// edge; compact styles add their transparent shadow inset on the sides and bottom.
    static func frame(column: PopupSettings.Position, style: AlertStyle, cardHeight: CGFloat, top: CGFloat, visible: CGRect) -> CGRect {
        let card = min(cardHeight, top - visible.minY - margin)
        let size = CGSize(width: AlertStyle.width + 2 * style.inset, height: card + style.inset)
        let x = column == .topRight ? visible.maxX - margin - AlertStyle.width - style.inset : visible.midX - size.width / 2
        return CGRect(x: x, y: top - size.height, width: size.width, height: size.height)
    }
}

/// NtfyBar's side of the kit: maps each `PopupContent` to a `PopupCard` and draws its body (blocks, tags, attachment).
struct PopupView: View {
    @ObservedObject var feed: PopupFeed
    let perform: PopupPanel.Perform
    let relayout: () -> Void
    var forceOpen = false    // renders and Guide pictures: draw Capsule/Island open without hover or focus
    var forceContrast = false  // renders of the Increase Contrast look

    private let theme = Theme.look
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(feed: PopupFeed, perform: @escaping PopupPanel.Perform, relayout: @escaping () -> Void,
         forceOpen: Bool = false, forceContrast: Bool = false) {
        self.feed = feed
        self.perform = perform
        self.relayout = relayout
        self.forceOpen = forceOpen
        self.forceContrast = forceContrast
    }

    /// One message on its own (renders, Guide, demo).
    init(state: PopupState, perform: @escaping PopupPanel.Perform = { _, _ in }, relayout: @escaping () -> Void = {},
         forceOpen: Bool = false, forceContrast: Bool = false) {
        self.init(feed: PopupFeed([state]), perform: perform, relayout: relayout, forceOpen: forceOpen, forceContrast: forceContrast)
    }

    /// The message's body and buttons alone, as a popup has them, for a row opened in the bell's panel.
    var bare: some View { cards(bare: true).environment(\.pdTheme, theme) }

    /// The body and attachment links belong to this message, even inside a group.
    static func openLink(_ url: URL, in state: PopupState) {
        guard SafeOpen.isAllowed(url) else { return }
        if let open = state.openLink { open(url) } else { NSWorkspace.shared.open(url) }
    }

    private func cards(bare: Bool = false) -> some View {
        PopupCardView(shape: style, cards: feed.items.map(card), open: open, attached: feed.attached, forceContrast: forceContrast,
                      onHover: { inside in
                          feed.hovering = inside
                          if inside { feed.raise() }
                      },
                      onClose: closeAll, block: feed.mode == .block ? Self.block(feed) : nil, bare: bare) { i, signal in
            if feed.items.indices.contains(i) {
                let state = feed.items[i]
                details(state, signal: signal).environment(\.openURL, OpenURLAction { url in
                    Self.openLink(url, in: state)
                    return .handled
                })
            }
        }
    }

    private var style: AlertStyle { feed.style }
    private var open: Bool { forceOpen || feed.isOpen }

    var body: some View {
        cards()
        .environment(\.pdTheme, theme)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
        .padding(.horizontal, style.inset).padding(.bottom, style.inset)
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : .spring(duration: 0.3), value: open)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: feed.clicked)
        .onChange(of: open) {
            if feed.move.hasPlacement { DispatchQueue.main.async { relayout() } }
        }
        // A row opening or closing grows or shrinks the panel downward from its fixed top.
        .onChange(of: feed.clicked) { DispatchQueue.main.async { relayout() } }
        .onChange(of: feed.auto) { DispatchQueue.main.async { relayout() } }
        .onChange(of: feed.items.map(\.failed)) { DispatchQueue.main.async { relayout() } }  // a failed row opens
        .onChange(of: feed.items.count) { DispatchQueue.main.async { relayout() } }
    }

    private var accessibilityLabel: String {
        let c = feed.lead.content
        if feed.mode == .block { return Self.header(feed) }
        if style == .thread, feed.items.count > 1 { return localized("Thread, \(feed.items.count) messages") }
        if let p = c.priority { return "\(PopupContent.priorityInfo(p).word), \(c.header): \(c.title)" }
        return "\(c.header): \(c.title)"
    }

    /// "7 messages · 2 urgent": everything the × dismisses.
    static func header(_ feed: PopupFeed) -> String {
        let urgent = feed.items.filter { $0.content.urgency == .urgent }.count
        return urgent > 0 ? localized("\(feed.items.count) messages · \(urgent) urgent") : localized("\(feed.items.count) messages")
    }

    /// The group block for `feed`: its rows (every message not in the Thread), which are open, and "+N more".
    static func block(_ feed: PopupFeed) -> PopupBlock {
        let rows = feed.items.indices.filter { feed.items[$0].style != .thread }
        let hidden = PopupBlock.split(rows).hidden.map { feed.items[$0] }
        let urgent = hidden.filter { $0.content.urgency == .urgent }.count
        // A failed button keeps its row open, so the Failed ✗ label stays in view.
        let failed = feed.items.filter { $0.failed != nil }.map(\.content.key)
        return PopupBlock(header: header(feed), rows: rows, open: feed.clicked.union(feed.auto).union(failed),
                          alwaysOpen: feed.alwaysExpanded,
                          more: hidden.isEmpty ? nil : (urgent > 0 ? localized("+\(hidden.count) more · \(urgent) urgent") : localized("+\(hidden.count) more")),
                          moreHelp: localized("Open History"),
                          maxHeight: feed.maxHeight, onMore: { PopupPanel.openHistory() }, onToggle: { feed.toggle($0) })
    }

    /// Thread's × and the block's "Dismiss All": every message's own Dismiss (marks it read), else just closes it.
    func closeAll() {
        let all = { PopupCardView<EmptyView>.dismissAll(feed.items.map(card)) }
        // Only several at once is a bulk close; a lone Thread's × is its own Dismiss.
        if feed.items.count > 1 { PopupPanel.closingAll(all) } else { all() }
    }

    func card(_ state: PopupState) -> PopupCard {
        let c = state.content
        // A Dismiss used while several were up marks the group as triage (never a Ko-fi moment), the last one too,
        // also when it is left as a lone card: the row's ✕ and that card's Dismiss button run the same closure.
        let dismissThis = {
            if feed.items.count > 1 { feed.triaged = true }
            let run = { if let dismiss = c.buttons.first(where: { $0.action == .dismiss }) { perform(dismiss, state) } else { PopupPanel.dismiss(state, step: NoticeStep(what: .dismissed, who: .you)) } }
            if feed.triaged { PopupPanel.closingAll(run) } else { run() }
        }
        return PopupCard(
            id: c.key, title: c.title, titleRepeatsMeta: c.title == c.header && !c.blocks.isEmpty, meta: c.header, group: c.topicId?.uuidString ?? c.header,
            trailing: c.date?.formatted(date: .omitted, time: .shortened),
            // State is symbol + word, never colour alone. Plugin popups and the flood notice have no priority word.
            stateWord: c.priority.map { PopupContent.priorityInfo($0).word },
            stateIsRoutine: c.priority == 3,
            stateSymbol: c.priority.map { PopupContent.priorityInfo($0).icon } ?? c.icon,
            level: c.accent.level,
            // The block row's ✕ and "Dismiss All": the message's own Dismiss (marks it read), else just closes it.
            close: PopupCard.Action(id: "close", label: localized("Dismiss"), systemImage: "xmark", help: localized("Dismiss"), perform: dismissThis),
            actions: c.buttons.map { b in
                // Sender-defined buttons carry a glyph (↗ opens a link, ⇄ sends a request) and show their host on hover.
                let glyph: String? = b.senderHost == nil ? nil : { if case .http = b.action { "arrow.left.arrow.right" } else { "arrow.up.right" } }()
                // NtfyBar's own Copy only: a plugin may name any button "copy".
                let isCopy = if case .copy = b.action { b.id == "copy" && b.label == localized("Copy") } else { false }
                let symbol = isCopy ? (state.flashed == b.id ? "checkmark" : state.failed == b.id ? "exclamationmark.triangle" : "doc.on.doc") : nil
                return PopupCard.Action(
                    id: b.id,
                    label: state.flashed == b.id ? (b.id == "copy" ? localized("Copied ✓") : localized("Done ✓")) : state.failed == b.id ? localized("Failed ✗") : b.label,
                    systemImage: glyph, symbol: symbol, prominent: b.style == .prominent, isDismiss: b.action == .dismiss,
                    help: b.senderHost.map { localized("From the message: \($0)") } ?? (symbol == nil ? "" : localized("Copy the message")),
                    accessibilityLabel: b.senderHost.map { localized("\(b.label), link to \($0)") } ?? b.label,
                    perform: { if b.action == .dismiss { dismissThis() } else { perform(b, state) } })
            } + (state.snooze.map { snooze in
                [PopupCard.Action(id: "ntfybar.snooze", label: localized("Snooze"), help: localized("Show this pop-up again later"),
                                  menu: [(SnoozeLabel.minutes15, 900), (.hour1, 3600), (.hours4, 14_400)].map { choice, seconds in
                    .init(title: choice.title) { snooze(seconds) }
                }, perform: {})]
            } ?? []),
            agentCopy: state.copyForAgent.map { _ in
                PopupCard.Action(id: "ntfybar.agent-copy", label: state.agentCopied ? AgentCopyNotice.copied : AgentCopyNotice.label,
                                 systemImage: state.agentCopied ? "checkmark" : "doc.on.doc",
                                 help: AgentCopyNotice.tip, perform: state.agentCopy)
            })
    }

    private enum SnoozeLabel {
        case minutes15, hour1, hours4

        var title: String {
            switch self {
            case .minutes15: localized("15 minutes")
            case .hour1: localized("1 hour")
            case .hours4: localized("4 hours")
            }
        }
    }

    /// Blocks, tags and attachment: the body every style shows when open.
    private func details(_ state: PopupState, signal: Color) -> some View {
        let c = state.content
        let texts = c.blocks.map { if case let .text(text, markdown) = $0 { Self.renderedText(text, markdown: markdown) } else { AttributedString() } }
        let tags = c.tags.isEmpty ? [] : PopupContent.unsaidTags(c.tags, in: [c.title] + texts.map { String($0.characters) })
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(c.blocks.enumerated()), id: \.offset) { i, block in blockView(block, text: texts[i], state: state, signal: signal) }
            if !tags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in  // 11 pt minimum
                        Text(tag).font(PDType.small).foregroundStyle(theme.secondaryInk)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(theme.stroke))
                    }
                }
            }
            if let attachment = c.attachment {
                if let picture = state.picture {
                    Image(decorative: picture, scale: 1).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 180, alignment: .leading)
                }
                if let url = attachment.url {
                    Link(destination: url) { Label(attachment.label, systemImage: "paperclip").foregroundStyle(theme.accent) }.font(PDType.meta)
                } else {
                    Label(attachment.label, systemImage: "paperclip").font(PDType.meta).foregroundStyle(theme.secondaryInk)
                }
            }
        }
    }

    private static func renderedText(_ text: String, markdown: Bool) -> AttributedString {
        if markdown, let md = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return md
        }
        return AttributedString(text)
    }

    private static let bodyLines = 8

    /// More than `bodyLines`, a wrapped line counted as the lines it takes: nothing is cut without a "Show more". Measured
    /// at the narrowest body (an open row in a group).
    static func isLong(_ text: String) -> Bool {
        if text.count > 600 { return true }
        let font = NSFont.systemFont(ofSize: 13)
        let box = (text as NSString).boundingRect(with: CGSize(width: 450, height: CGFloat.greatestFiniteMagnitude),
                                                  options: [.usesLineFragmentOrigin], attributes: [.font: font])
        return box.height > (CGFloat(bodyLines) + 0.5) * NSLayoutManager().defaultLineHeight(for: font)
    }

    /// The message in one piece, a trailing block of details quieter.
    private func messageText(_ text: AttributedString) -> Text {
        var rendered = text
        if let start = PopupContent.footerStart(in: String(rendered.characters)), let index = AttributedString.Index(start, within: rendered) {
            rendered[index...].font = PDType.font(12, .regular)
            rendered[index...].foregroundColor = theme.secondaryInk
        }
        return Text(Self.linked(rendered, theme.accent))
    }

    @ViewBuilder
    private func blockView(_ block: PopupContent.Block, text: AttributedString, state: PopupState, signal: Color) -> some View {
        switch block {
        case .text:
            let long = Self.isLong(String(text.characters))
            VStack(alignment: .leading, spacing: 4) {
                messageText(text)
                .font(PDType.font(13, .regular))
                .foregroundStyle(theme.ink)
                .lineLimit(state.expanded ? nil : Self.bodyLines)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                if long {
                    Button(state.expanded ? "Show less" : "Show more") {
                        state.expanded.toggle()
                        DispatchQueue.main.async { relayout() }
                    }
                    .buttonStyle(.plain).font(PDType.meta).foregroundStyle(theme.accent)
                }
            }
        case let .keyValue(rows):
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        Text(row.key).font(PDType.meta).foregroundStyle(theme.secondaryInk)
                        Text(row.value).font(PDType.font(13, .regular)).foregroundStyle(theme.ink).textSelection(.enabled)
                    }
                }
            }
        case let .progress(value, label):
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: min(max(value, 0), 1)).tint(signal)
                if let label { Text(label).font(PDType.meta).foregroundStyle(theme.secondaryInk) }
            }
        case let .badge(text):
            Text(text).font(PDType.font(12, .semibold)).foregroundStyle(theme.ink).padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(signal.opacity(0.18)))
        }
    }
}

extension PopupView {
    /// Links drawn in the accent (Text ignores .tint for them on macOS).
    static func linked(_ text: AttributedString, _ color: Color) -> AttributedString {
        var text = text
        for run in text.runs where run.link != nil { text[run.range].foregroundColor = color }
        return text
    }
}

/// Made-up messages, one per case, for Settings › Preview, the Guide pictures and the review renders. Fixed date,
/// example.com only, built through the real `PopupContent.forMessage`.
enum PopupFixtures {
    static let date: TimeInterval = 1_796_000_000

    static func message(_ label: String, title: String, body: String, priority: Int, click: String? = nil,
                        actions: [NtfyAction]? = nil, tags: [String]? = nil, attachment: NtfyAttachment? = nil,
                        markdown: Bool = false, minutesAgo: Int = 0, topic: Int = 1) -> PopupContent {
        let time = date - Double(minutesAgo * 60)
        let n = NtfyMessage(id: "fixture-\(priority)-\(topic)-\(minutesAgo)", time: Int64(time), topic: "ntfybar-fixture", title: title,
                            message: body, priority: priority, tags: tags, click: click, actions: actions,
                            attachment: attachment, contentType: markdown ? "text/markdown" : nil)
        let m = Message(topicId: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", topic))!, ntfy: n,
                        receivedAt: Date(timeIntervalSince1970: time), isCatchUp: false, raw: "{}")
        return PopupContent.forMessage(PopupRequest(message: m, label: label, settings: PopupSettings()))
    }

    static func content(_ u: PopupUrgency) -> PopupContent {
        switch u {
        case .low:
            message(localized("Backups"), title: localized("Backup finished"), body: localized("1,204 files, 3.1 GB, no errors."), priority: 2)
        case .normal:
            message(localized("CI builds"), title: localized("main deployed"), body: localized("Build #482 passed and went live in 3 m 12 s."), priority: 3,
                    click: "https://example.com/builds/482")
        case .high:
            message(localized("Home"), title: localized("Door sensor offline"), body: localized("The front door sensor hasn't reported for 15 minutes."), priority: 4)
        case .urgent:
            message(localized("Home server"), title: localized("Disk almost full"), body: localized("Volume 1 is at **94%**. The nightly snapshot may fail."), priority: 5,
                    actions: [NtfyAction(action: "view", label: localized("Open dashboard"), url: "https://example.com/storage")],
                    tags: ["warning"], markdown: true)
        }
    }

    /// Seven high and urgent messages at once (oldest first) for the group block pictures and tests.
    static func group() -> [PopupContent] {
        let all = [
            message(localized("Home"), title: localized("Door sensor offline"), body: localized("The front door sensor hasn't reported for 15 minutes."), priority: 4,
                    minutesAgo: 9, topic: 4),
            message(localized("CI builds"), title: localized("Nightly build failed"), body: localized("Step **test** failed on build-3: 2 tests."), priority: 4,
                    click: "https://example.com/builds/483", markdown: true, minutesAgo: 6, topic: 2),
            message(localized("Home server"), title: localized("Disk almost full"), body: localized("Volume 1 is at **94%**. The nightly snapshot may fail."), priority: 5,
                    actions: [NtfyAction(action: "view", label: localized("Open dashboard"), url: "https://example.com/storage")],
                    markdown: true, minutesAgo: 3, topic: 1),
            message(localized("Backups"), title: localized("Offsite copy is late"), body: localized("The offsite NAS hasn't confirmed last night's copy."), priority: 4,
                    minutesAgo: 2, topic: 3),
            message(localized("Alerts"), title: localized("Certificate expires in 3 days"), body: localized("example.com renews on Friday; one auto-renew failed."),
                    priority: 4, minutesAgo: 1, topic: 5),
            message(localized("Home"), title: localized("Water leak under the sink"), body: localized("The kitchen leak sensor is wet."), priority: 5, topic: 4),
            message(localized("CI builds"), title: localized("Deploy waiting for approval"), body: localized("Release 4.19.0 is waiting in the prod queue."), priority: 4,
                    click: "https://example.com/deploys/4.19.0", topic: 2),
        ]
        return all.enumerated().map { i, c in
            var c = c
            c.key = "group-\(i)"
            return c
        }
    }

    /// Two chatty topics for Thread pictures (oldest first): a backup that starts and finishes with a log, then a parcel.
    static func thread() -> [PopupContent] {
        [message(localized("nas-backup"), title: localized("Nightly backup started"), body: localized("Hyper Backup task **Photos** started on the NAS."),
                 priority: 2, markdown: true, minutesAgo: 16, topic: 3),
         message(localized("nas-backup"), title: localized("Backup finished"), body: localized("Task **Photos**: 412 GB in 3 h 12 min, `0 errors`."), priority: 3,
                 attachment: NtfyAttachment(name: "backup-2026-12-09.log", url: "https://example.com/backup.log", size: 14_336),
                 markdown: true, minutesAgo: 4, topic: 3),
         message(localized("home"), title: localized("Parcel at the front door"), body: localized("The camera saw a courier at **2:53**."), priority: 3,
                 actions: [NtfyAction(action: "view", label: localized("Open camera"), url: "https://example.com/camera")],
                 attachment: NtfyAttachment(name: "door-0253.jpg", url: "https://example.com/door-0253.jpg", size: 225_280),
                 markdown: true, topic: 4)]
    }
}

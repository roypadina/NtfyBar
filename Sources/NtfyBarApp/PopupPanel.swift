import AppKit
import Combine
import NtfyBarCore
import SwiftUI

/// The popup kit's shape enum (PopupStyles.swift) is the one stored in the config.
typealias PopupShape = AlertStyle

/// A borderless nonactivating NSPanel can never become key by default. Overriding canBecomeKey lets a click make it
/// key WITHOUT calling makeKey ourselves — no focus stealing. Key holds a compact popup open. The popup has no
/// keyboard shortcuts (Roy): the menu bar menu (Recent, History…, Dismiss All Popups) is the keyboard path.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// One message in a popup: Hairline, Capsule and Island panels hold one, a Thread panel one per bubble. Buttons act on it.
@MainActor
final class PopupState: ObservableObject {
    @Published var content: PopupContent
    /// Resolved once at show time; in-place updates (flood count, plugin reply) keep it.
    // shortcut: a Settings change applies to the next popup, not to open ones.
    let style: AlertStyle
    @Published var expanded = false  // "Show more" on a long body
    @Published var flashed: String?  // button id that just succeeded (Copied ✓ / Done ✓)
    @Published var failed: String?

    init(_ content: PopupContent, style: AlertStyle? = nil) {
        self.content = content
        self.style = style ?? content.urgency.defaultStyle
    }
}

/// One panel: its messages (oldest first) and the panel-wide state.
@MainActor
final class PopupFeed: ObservableObject {
    let style: AlertStyle
    @Published var items: [PopupState] { didSet { watch() } }
    @Published var hovering = false  // pointer over the drawn shape (0.3 s exit delay); the timeout pauses on it
    @Published var isKey = false     // clicked into: holds a compact popup open
    @Published var attached = false  // Island only: hugs the menu bar (first in its column)
    /// Open card height, set by the panel after measuring.
    var cardHeight: CGFloat = 0
    var raise: () -> Void = {}
    var observers: [NSObjectProtocol] = []
    private var watching: [AnyCancellable] = []

    init(_ items: [PopupState]) {
        self.style = items[0].style
        self.items = items
        watch()
    }

    var lead: PopupState { items[items.count - 1] }

    /// Open without the pointer, so the stack reserves the full height.
    var pinnedOpen: Bool { isKey || items.contains { $0.failed != nil } }

    /// Hovered, clicked into, failed or flashing: a compact popup shows its full card.
    var isOpen: Bool { style.collapsed == nil || hovering || pinnedOpen || lead.flashed != nil }

    /// Height the stack reserves: what is drawn. An opening popup pushes the ones below it down, never covers them.
    var visualHeight: CGFloat {
        guard let collapsed = style.collapsed, !isOpen else { return cardHeight }
        return collapsed.height
    }

    /// False while the stack has no room for it (it waits, hidden, and its timeout pauses).
    var shown = true

    /// A message's own change (Copied ✓, plugin reply) redraws the panel.
    private func watch() {
        watching = items.map { $0.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() } }
    }
}

/// Floating, non-activating popups (MeetAlert AlertPanel mechanics): shown with orderFrontRegardless (never steals
/// focus), stacked under the menu bar on the mouse's screen, reflowed on dismiss, closed with
/// `contentView = nil; close()` (orderOut leaks hosting views). A Thread-style message joins the open Thread panel.
@MainActor
enum PopupPanel {
    typealias Perform = (PopupContent.Button, PopupState) -> Void

    private struct Entry {
        let key: String
        let panel: NSPanel
        let feed: PopupFeed
        var timer: Task<Void, Never>?
    }

    private static var active: [Entry] = []
    private static let gap: CGFloat = 10
    private static let margin: CGFloat = 12
    private static let previewKey = "preview"
    private(set) static var lastPreview: PopupUrgency = .normal

    static var count: Int { active.count }
    static var isPreviewShowing: Bool { find(key: previewKey) != nil }

    /// Settings › Popup style: a made-up popup for `urgency` whose buttons only close it. Nothing opens, copies or sends;
    /// no sound, no announcement, no timeout.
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

    static func show(_ content: PopupContent, style: AlertStyle, announce: Bool = true, perform: @escaping Perform) {
        SupportPanel.interrupt()  // a Ko-fi card still open counts as "Ask me in 2 weeks"
        if let (i, state) = find(key: content.key) {
            state.content = content  // e.g. flood counter, plugin reply; the style stays
            front(i)
            return
        }
        // One Thread panel for every topic (the preview gets its own).
        let key = style == .thread && content.key != previewKey ? "thread" : content.key
        if style == .thread, let i = active.firstIndex(where: { $0.key == key }) {
            active[i].feed.items.append(PopupState(content, style: style))
            front(i)
            if announce { speak(content) }
            return
        }
        // No screen (waking from sleep, displays not attached yet): retry instead of losing it.
        guard let screen = screenUnderMouse() else {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(30))
                show(content, style: style, announce: announce, perform: perform)
            }
            return
        }
        let feed = PopupFeed([PopupState(content, style: style)])
        let panel = makePanel(level: content.level, style: style)
        feed.raise = { [weak panel] in
            panel?.orderFrontRegardless()
            if style == .thread { keepCardsOnTop() }
        }
        feed.observers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: panel, queue: .main) { [weak feed] note in
                MainActor.assumeIsolated { feed?.isKey = note.name == NSWindow.didBecomeKeyNotification }
            }
        }
        panel.contentView = NSHostingView(rootView: PopupView(feed: feed, perform: perform, relayout: { relayout() }))
        measure(panel, feed)
        // High and urgent cards go above the Thread in the stack, so it never pushes them down or covers them.
        let at = style == .thread ? active.count : active.firstIndex { $0.feed.style == .thread } ?? active.count
        active.insert(Entry(key: key, panel: panel, feed: feed), at: at)
        let layout = frames(on: screen)[at]
        let final = layout.frame
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = 0
        panel.setFrame(reduce ? final : final.offsetBy(dx: 0, dy: 14), display: false)
        feed.shown = layout.shown
        if layout.shown { panel.orderFrontRegardless() }  // no room: it waits hidden until the stack shrinks
        if style == .thread { keepCardsOnTop() }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduce ? 0.12 : 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(final, display: true)
        }
        restartTimer(at: at)
        if at < active.count - 1 { relayout() }  // the Thread below moves down
        if announce { speak(content) }
    }

    /// A panel's timeout: 0 (stays) if any message stays, else the longest.
    static func timeout(_ seconds: [Int]) -> Int { seconds.contains(0) ? 0 : seconds.max() ?? 0 }

    /// Cards (every style but Thread) stay in front of the Thread.
    private static func keepCardsOnTop() {
        for e in active where e.feed.style != .thread && e.feed.shown { e.panel.orderFrontRegardless() }
    }

    /// The panel never takes VoiceOver focus (non-activating, app never active): speak it (A11Y-6).
    private static func speak(_ content: PopupContent) {
        let word = content.priority.map { PopupContent.priorityInfo($0).word + ": " } ?? ""
        AccessibilityNotification.Announcement("\(word)\(content.header): \(content.title)").post()
    }

    private static func front(_ i: Int) {
        if active[i].feed.shown { active[i].panel.orderFrontRegardless() }  // a hidden one waits for relayout
        if active[i].feed.style == .thread { keepCardsOnTop() }
        restartTimer(at: i)
        relayout()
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

    /// One message: a Thread with others left keeps its panel and drops the bubble.
    static func dismiss(_ state: PopupState) {
        guard let i = active.firstIndex(where: { $0.feed.items.contains { $0 === state } }) else { return }
        let feed = active[i].feed
        guard feed.items.count > 1 else { remove(at: i); return }
        feed.items.removeAll { $0 === state }
        restartTimer(at: i)
        relayout()
    }

    static func dismissAll() {
        while !active.isEmpty { remove(at: 0, animated: false) }
    }

    private static func makePanel(level: PopupSettings.Level, style: AlertStyle) -> NSPanel {
        let panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: AlertStyle.width + 2 * style.inset, height: 120),
                                 styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false  // Swift owns it via `active`
        panel.isFloatingPanel = true
        panel.hasShadow = style.inset == 0  // compact styles draw their own shadow inside the transparent inset
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hidesOnDeactivate = false
        switch level {
        case .floating:
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary]
        case .overFullScreen:
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        }
        return panel
    }

    /// Counts down only while the pointer is outside the popup; 0 = stays. A Thread restarts on each change and uses its
    /// longest timeout; one message that stays keeps the whole Thread.
    private static func restartTimer(at i: Int) {
        active[i].timer?.cancel()
        let feed = active[i].feed
        let seconds = timeout(feed.items.map(\.content.timeoutSec))
        guard seconds > 0 else { active[i].timer = nil; return }
        active[i].timer = Task { @MainActor in
            var left = Double(seconds)
            while left > 0 {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
                if !feed.hovering && feed.shown { left -= 0.25 }
            }
            if let i = active.firstIndex(where: { $0.feed === feed }) { remove(at: i) }
        }
    }

    private static func remove(at i: Int, animated: Bool = true) {
        let entry = active.remove(at: i)
        entry.timer?.cancel()
        entry.feed.observers.forEach(NotificationCenter.default.removeObserver)
        let panel = entry.panel
        let finish = {
            // close, not orderOut: a hidden panel keeps rendering forever (MeetAlert CPU leak)
            panel.contentView = nil
            panel.close()
        }
        guard animated else { finish(); relayout(); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                finish()
                relayout()
            }
        })
    }

    /// The card is always laid out open (compact styles only hide part of it), so this is the open height.
    private static func measure(_ panel: NSPanel, _ feed: PopupFeed) {
        guard let view = panel.contentView else { return }
        view.layoutSubtreeIfNeeded()
        let maxHeight = (screenUnderMouse()?.visibleFrame.height ?? 800) * 0.8
        feed.cardHeight = min(max(view.fittingSize.height - feed.style.inset, 40), maxHeight)
    }

    // shortcut: reflow moves every open popup onto the mouse's current screen — right for the
    // common case (one screen of popups); per-popup screens if multi-display stacks matter.
    static func relayout() {
        guard let screen = screenUnderMouse() else { return }
        for entry in active { measure(entry.panel, entry.feed) }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let layout = frames(on: screen)
        var reshown = false
        for (entry, l) in zip(active, layout) where entry.feed.shown != l.shown {
            entry.feed.shown = l.shown
            if l.shown {
                entry.panel.setFrame(l.frame, display: false)
                entry.panel.orderFrontRegardless()
                reshown = true
            } else {
                entry.feed.hovering = false  // the pointer can't leave a hidden panel; its timeout must count again later
                entry.panel.orderOut(nil)  // back when there is room; closed for good only by remove(at:)
            }
        }
        if reshown { keepCardsOnTop() }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduce ? 0 : 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for (entry, l) in zip(active, layout) where l.shown { entry.panel.animator().setFrame(l.frame, display: true) }
        }
    }

    private static func screenUnderMouse() -> NSScreen? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(location) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Lays out every open popup and marks which Islands hug the menu bar.
    private static func frames(on screen: NSScreen) -> [Placement] {
        let items = active.map { StackItem(position: $0.feed.lead.content.position, style: $0.feed.style,
                                           visualHeight: $0.feed.visualHeight, cardHeight: $0.feed.cardHeight) }
        let menuBarBottom = min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        let layout = stackFrames(items, visible: screen.visibleFrame, menuBarBottom: menuBarBottom)
        for (entry, l) in zip(active, layout) where entry.feed.attached != l.attached { entry.feed.attached = l.attached }
        return layout
    }

    struct Placement {
        var frame: CGRect
        var attached = false  // Island only: hugs the menu bar
        var shown = true      // false: no room left in the column
    }

    struct StackItem {
        var position: PopupSettings.Position
        var style: AlertStyle
        var visualHeight: CGFloat
        var cardHeight: CGFloat
        var panelSize: CGSize { CGSize(width: AlertStyle.width + 2 * style.inset, height: cardHeight + style.inset) }
    }

    /// Top-down stack per position column, each popup `gap` below the drawn height of the one above, so an opening
    /// popup pushes the ones below it down and never moves itself. Only the first popup of a column, if an Island, hugs
    /// the menu bar (and notch); a later Island is drawn detached. Popups past the bottom of the visible frame wait hidden.
    static func stackFrames(_ items: [StackItem], visible: CGRect, menuBarBottom: CGFloat) -> [Placement] {
        var result = Array(repeating: Placement(frame: .zero), count: items.count)
        for position in PopupSettings.Position.allCases {
            let column = items.indices.filter { items[$0].position == position }
            guard let first = column.first else { continue }
            let attached = items[first].style == .island
            let top = attached ? menuBarBottom : visible.maxY - margin
            let offsets = stackOffsets(column.map { items[$0].visualHeight }, fit: column.map { items[$0].cardHeight },
                                       gap: gap, room: top - visible.minY)
            for (i, offset) in zip(column, offsets) {
                let item = items[i]
                let size = item.panelSize
                let x = position == .topRight ? visible.maxX - margin - AlertStyle.width - item.style.inset : visible.midX - size.width / 2
                result[i] = Placement(frame: CGRect(x: x, y: top - (offset ?? 0) - size.height, width: size.width, height: size.height),
                                      attached: attached && i == first, shown: offset != nil)
            }
        }
        return result
    }

    /// Distance from the stack top for each popup; nil once the column runs out of room (that popup and every later one
    /// wait hidden). A popup shows only if its open card (`fit`) fits, so opening it never pushes it off screen or hides
    /// it under the pointer. The first popup always shows.
    static func stackOffsets(_ heights: [CGFloat], fit: [CGFloat]? = nil, gap: CGFloat, room: CGFloat) -> [CGFloat?] {
        var next: CGFloat = 0
        var full = false
        return heights.indices.map { i in
            if full || (next > 0 && next + (fit?[i] ?? heights[i]) > room) { full = true; return nil }
            defer { next += heights[i] + gap }
            return next
        }
    }
}

/// NtfyBar's side of the kit: maps each `PopupContent` to a `PopupCard` and draws its body (blocks, tags, attachment).
struct PopupView: View {
    @ObservedObject var feed: PopupFeed
    let perform: PopupPanel.Perform
    let relayout: () -> Void
    var forceOpen = false    // renders and Guide pictures: draw Capsule/Island open without hover or focus
    var forceOpaque = false  // renders of the Increase Contrast look

    @Environment(\.popupTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(feed: PopupFeed, perform: @escaping PopupPanel.Perform, relayout: @escaping () -> Void,
         forceOpen: Bool = false, forceOpaque: Bool = false) {
        self.feed = feed
        self.perform = perform
        self.relayout = relayout
        self.forceOpen = forceOpen
        self.forceOpaque = forceOpaque
    }

    /// One message on its own (renders, Guide, demo).
    init(state: PopupState, perform: @escaping PopupPanel.Perform = { _, _ in }, relayout: @escaping () -> Void = {},
         forceOpen: Bool = false, forceOpaque: Bool = false) {
        self.init(feed: PopupFeed([state]), perform: perform, relayout: relayout, forceOpen: forceOpen, forceOpaque: forceOpaque)
    }

    private var style: AlertStyle { feed.style }
    private var open: Bool {
        style.collapsed == nil || forceOpen || feed.hovering || feed.pinnedOpen || feed.lead.flashed != nil
    }

    var body: some View {
        PopupCardView(shape: style, cards: feed.items.map(card), open: open, attached: feed.attached, forceOpaque: forceOpaque,
                      onHover: { inside in
                          feed.hovering = inside
                          if inside { feed.raise() }
                      },
                      onClose: closeAll) { i, signal in
            if feed.items.indices.contains(i) { details(feed.items[i], signal: signal) }
        }
        // Every link in the body goes through the same gate as every other open.
        .environment(\.openURL, OpenURLAction { url in
            if SafeOpen.isAllowed(url) { NSWorkspace.shared.open(url) }
            return .handled
        })
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
        .padding(.horizontal, style.inset).padding(.bottom, style.inset)
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : .spring(duration: 0.3), value: open)
        .onChange(of: feed.isOpen) { relayout() }  // opening pushes the popups below down; closing pulls them back
        .onChange(of: feed.items.count) { DispatchQueue.main.async { relayout() } }
    }

    private var accessibilityLabel: String {
        let c = feed.lead.content
        if style == .thread { return "Thread, \(feed.items.count) message\(feed.items.count == 1 ? "" : "s")" }
        return "\(c.priority.map { "\(PopupContent.priorityInfo($0).word), " } ?? "")\(c.header): \(c.title)"
    }

    /// Thread's ×: every message's own Dismiss (marks it read), else just closes it.
    private func closeAll() {
        for state in feed.items {
            if let dismiss = state.content.buttons.first(where: { $0.action == .dismiss }) {
                perform(dismiss, state)
            } else {
                PopupPanel.dismiss(state)
            }
        }
    }

    private func card(_ state: PopupState) -> PopupCard {
        let c = state.content
        return PopupCard(
            id: c.key, title: c.title, meta: c.header, group: c.topicId?.uuidString ?? c.header,
            trailing: c.date?.formatted(date: .omitted, time: .shortened),
            // State is symbol + word, never colour alone. Plugin popups and the flood notice have no priority word.
            stateWord: c.priority.map { PopupContent.priorityInfo($0).word },
            stateSymbol: c.priority.map { PopupContent.priorityInfo($0).icon } ?? c.icon,
            level: c.accent.level,
            actions: c.buttons.map { b in
                // Sender-defined buttons carry a glyph (↗ opens a link, ⇄ sends a request) and show their host on hover.
                let glyph: String? = b.senderHost == nil ? nil : { if case .http = b.action { "arrow.left.arrow.right" } else { "arrow.up.right" } }()
                return PopupCard.Action(
                    id: b.id,
                    label: state.flashed == b.id ? (b.id == "copy" ? "Copied ✓" : "Done ✓") : state.failed == b.id ? "Failed ✗" : b.label,
                    systemImage: glyph, prominent: b.style == .prominent, isDismiss: b.action == .dismiss,
                    help: b.senderHost.map { "From the message: \($0)" } ?? "",
                    accessibilityLabel: b.senderHost.map { "\(b.label), link to \($0)" } ?? b.label,
                    perform: { perform(b, state) })
            })
    }

    /// Blocks, tags and attachment: the body every style shows when open.
    private func details(_ state: PopupState, signal: Color) -> some View {
        let c = state.content
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(c.blocks.enumerated()), id: \.offset) { _, block in blockView(block, state: state, signal: signal) }
            if !c.tags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(c.tags.enumerated()), id: \.offset) { _, tag in  // Pill's caption2 is under the popup's 11 pt minimum
                        Text(tag).font(theme.smallFont).foregroundStyle(theme.secondaryInk)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(theme.softFill.opacity(0.08), in: Capsule())
                    }
                }
            }
            if let attachment = c.attachment {
                if let url = attachment.url {
                    Link(destination: url) { Label(attachment.label, systemImage: "paperclip").foregroundStyle(theme.link) }.font(theme.metaFont)
                } else {
                    Label(attachment.label, systemImage: "paperclip").font(theme.metaFont).foregroundStyle(theme.secondaryInk)
                }
            }
        }
    }

    @ViewBuilder
    private func blockView(_ block: PopupContent.Block, state: PopupState, signal: Color) -> some View {
        switch block {
        case let .text(text, markdown):
            let long = text.count > 600 || text.split(separator: "\n", omittingEmptySubsequences: false).count > 8
            VStack(alignment: .leading, spacing: 4) {
                Group {
                    if markdown, let md = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                        Text(Self.linked(md, theme.link))
                    } else {
                        Text(verbatim: text)
                    }
                }
                .font(theme.bodyFont)
                .foregroundStyle(theme.ink)
                .lineLimit(state.expanded ? nil : 8)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                if long {
                    Button(state.expanded ? "Show less" : "Show more") {
                        state.expanded.toggle()
                        DispatchQueue.main.async { relayout() }
                    }
                    .buttonStyle(.plain).font(theme.metaFont).foregroundStyle(theme.link)
                }
            }
        case let .keyValue(rows):
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        Text(row.key).font(theme.metaFont).foregroundStyle(theme.secondaryInk)
                        Text(row.value).font(theme.bodyFont).foregroundStyle(theme.ink).textSelection(.enabled)
                    }
                }
            }
        case let .progress(value, label):
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: min(max(value, 0), 1)).tint(signal)
                if let label { Text(label).font(theme.metaFont).foregroundStyle(theme.secondaryInk) }
            }
        case let .badge(text):
            Text(text).font(theme.badgeFont).foregroundStyle(theme.ink).padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(signal.opacity(0.18)))
        }
    }
}

extension PopupView {
    /// Links drawn in the theme's link colour (Text ignores .tint for them on macOS).
    static func linked(_ text: AttributedString, _ color: Color) -> AttributedString {
        var text = text
        for run in text.runs where run.link != nil { text[run.range].foregroundColor = color }
        return text
    }
}

extension PopupContent.Accent {
    var level: PopupLevel {
        switch self {
        case .info: .info
        case .success: .success
        case .warning: .warning
        case .critical: .critical
        }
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
        let n = NtfyMessage(id: "fixture-\(priority)-\(title.count)", time: Int64(time), topic: "ntfybar-fixture", title: title,
                            message: body, priority: priority, tags: tags, click: click, actions: actions,
                            attachment: attachment, contentType: markdown ? "text/markdown" : nil)
        let m = Message(topicId: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", topic))!, ntfy: n,
                        receivedAt: Date(timeIntervalSince1970: time), isCatchUp: false, raw: "{}")
        return PopupContent.forMessage(PopupRequest(message: m, label: label, settings: PopupSettings()))
    }

    static func content(_ u: PopupUrgency) -> PopupContent {
        switch u {
        case .low:
            message("Backups", title: "Backup finished", body: "1,204 files, 3.1 GB, no errors.", priority: 2)
        case .normal:
            message("CI builds", title: "main deployed", body: "Build #482 passed and went live in 3 m 12 s.", priority: 3,
                    click: "https://example.com/builds/482")
        case .high:
            message("Home", title: "Door sensor offline", body: "The front door sensor hasn't reported for 15 minutes.", priority: 4)
        case .urgent:
            message("Home server", title: "Disk almost full", body: "Volume 1 is at **94%**. The nightly snapshot may fail.", priority: 5,
                    actions: [NtfyAction(action: "view", label: "Open dashboard", url: "https://example.com/storage")],
                    tags: ["warning"], markdown: true)
        }
    }

    /// Two chatty topics for Thread pictures (oldest first): a backup that starts and finishes with a log, then a parcel.
    static func thread() -> [PopupContent] {
        [message("nas-backup", title: "Nightly backup started", body: "Hyper Backup task **Photos** started on the NAS.",
                 priority: 2, markdown: true, minutesAgo: 16, topic: 3),
         message("nas-backup", title: "Backup finished", body: "Task **Photos**: 412 GB in 3 h 12 min, `0 errors`.", priority: 3,
                 attachment: NtfyAttachment(name: "backup-2026-12-09.log", url: "https://example.com/backup.log", size: 14_336),
                 markdown: true, minutesAgo: 4, topic: 3),
         message("home", title: "Parcel at the front door", body: "The camera saw a courier at **2:53**.", priority: 3,
                 actions: [NtfyAction(action: "view", label: "Open camera", url: "https://example.com/camera")],
                 attachment: NtfyAttachment(name: "door-0253.jpg", url: "https://example.com/door-0253.jpg", size: 225_280),
                 markdown: true, topic: 4)]
    }
}

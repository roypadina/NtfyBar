import AppKit
import NtfyBarCore
import SwiftUI

/// A borderless nonactivating NSPanel can never become key by default. Overriding canBecomeKey lets a click make it
/// key WITHOUT calling makeKey ourselves — no focus stealing. Key holds a compact popup open. The popup has no
/// keyboard shortcuts (Roy): the menu bar menu (Recent, History…, Dismiss All Popups) is the keyboard path.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class PopupState: ObservableObject {
    @Published var content: PopupContent
    /// Resolved once at show time; in-place updates (flood count, plugin reply) keep it.
    // shortcut: a Settings change applies to the next popup, not to open ones.
    let style: AlertStyle
    @Published var expanded = false  // "Show more" on a long body
    @Published var hovering = false  // pointer over the visible card (0.3 s exit delay); the timeout pauses on it
    @Published var isKey = false     // clicked into: holds a compact popup open
    @Published var attached = false  // Island only: hugs the menu bar (first in its column)
    @Published var flashed: String?  // button id that just succeeded (Copied ✓ / Done ✓)
    @Published var failed: String?
    /// Open card height, set by the panel after measuring.
    var cardHeight: CGFloat = 0
    var hoverGeneration = 0
    var raise: () -> Void = {}
    var observers: [NSObjectProtocol] = []

    init(_ content: PopupContent, style: AlertStyle? = nil) {
        self.content = content
        self.style = style ?? content.urgency.defaultStyle
    }

    /// Open without the pointer, so the stack reserves the full height.
    var pinnedOpen: Bool { isKey || failed != nil }

    /// Height the stack reserves: closed unless pinned open (a hover-opened popup overlaps the one below and is raised).
    var visualHeight: CGFloat {
        guard let collapsed = style.collapsed, !pinnedOpen else { return cardHeight }
        return collapsed.height
    }
}

/// Floating, non-activating popups (MeetAlert AlertPanel mechanics): shown with orderFrontRegardless (never steals
/// focus), stacked under the menu bar on the mouse's screen, reflowed on dismiss, closed with
/// `contentView = nil; close()` (orderOut leaks hosting views).
@MainActor
enum PopupPanel {
    typealias Perform = (PopupContent.Button, PopupState) -> Void

    private struct Entry {
        let key: String
        let panel: NSPanel
        let state: PopupState
        var timer: Task<Void, Never>?
    }

    private static var active: [Entry] = []
    private static let gap: CGFloat = 10
    private static let margin: CGFloat = 12
    private static let previewKey = "preview"
    private(set) static var lastPreview: PopupUrgency = .normal

    static var count: Int { active.count }
    static var isPreviewShowing: Bool { active.contains { $0.key == previewKey } }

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
        if let i = active.firstIndex(where: { $0.key == content.key }) {
            active[i].state.content = content  // e.g. flood counter, plugin reply; the style stays
            active[i].panel.orderFrontRegardless()
            restartTimer(at: i)
            relayout()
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
        let state = PopupState(content, style: style)
        let panel = makePanel(level: content.level, style: style)
        state.raise = { [weak panel] in panel?.orderFrontRegardless() }
        state.observers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: panel, queue: .main) { [weak state] note in
                MainActor.assumeIsolated { state?.isKey = note.name == NSWindow.didBecomeKeyNotification }
            }
        }
        panel.contentView = NSHostingView(rootView: PopupView(state: state, perform: { perform($0, state) },
                                                              relayout: { relayout() }))
        measure(panel, state)
        active.append(Entry(key: content.key, panel: panel, state: state))
        let final = frames(on: screen)[active.count - 1]
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = 0
        panel.setFrame(reduce ? final : final.offsetBy(dx: 0, dy: 14), display: false)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduce ? 0.12 : 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(final, display: true)
        }
        restartTimer(at: active.count - 1)
        // The panel never takes VoiceOver focus (non-activating, app never active): speak it (A11Y-6).
        if announce {
            let word = content.priority.map { PopupContent.priorityInfo($0).word + ": " } ?? ""
            AccessibilityNotification.Announcement("\(word)\(content.header): \(content.title)").post()
        }
    }

    static func dismiss(key: String) {
        guard let i = active.firstIndex(where: { $0.key == key }) else { return }
        remove(at: i)
    }

    static func dismiss(_ state: PopupState) {
        guard let i = active.firstIndex(where: { $0.state === state }) else { return }
        remove(at: i)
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

    /// Counts down only while the pointer is outside the popup; 0 = stays.
    private static func restartTimer(at i: Int) {
        active[i].timer?.cancel()
        let state = active[i].state
        let seconds = state.content.timeoutSec
        guard seconds > 0 else { active[i].timer = nil; return }
        active[i].timer = Task { @MainActor in
            var left = Double(seconds)
            while left > 0 {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
                if !state.hovering { left -= 0.25 }
            }
            dismiss(state)
        }
    }

    private static func remove(at i: Int, animated: Bool = true) {
        let entry = active.remove(at: i)
        entry.timer?.cancel()
        entry.state.observers.forEach(NotificationCenter.default.removeObserver)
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
    private static func measure(_ panel: NSPanel, _ state: PopupState) {
        guard let view = panel.contentView else { return }
        view.layoutSubtreeIfNeeded()
        let maxHeight = (screenUnderMouse()?.visibleFrame.height ?? 800) * 0.8
        state.cardHeight = min(max(view.fittingSize.height - state.style.inset, 40), maxHeight)
    }

    // shortcut: reflow moves every open popup onto the mouse's current screen — right for the
    // common case (one screen of popups); per-popup screens if multi-display stacks matter.
    static func relayout() {
        guard let screen = screenUnderMouse() else { return }
        for entry in active { measure(entry.panel, entry.state) }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let rects = frames(on: screen)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduce ? 0 : 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for (entry, rect) in zip(active, rects) { entry.panel.animator().setFrame(rect, display: true) }
        }
    }

    private static func screenUnderMouse() -> NSScreen? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(location) } ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Lays out every open popup and marks which Islands hug the menu bar.
    private static func frames(on screen: NSScreen) -> [NSRect] {
        let items = active.map { StackItem(position: $0.state.content.position, style: $0.state.style,
                                           visualHeight: $0.state.visualHeight, cardHeight: $0.state.cardHeight) }
        let menuBarBottom = min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        let layout = stackFrames(items, visible: screen.visibleFrame, menuBarBottom: menuBarBottom)
        for (entry, l) in zip(active, layout) where entry.state.attached != l.attached { entry.state.attached = l.attached }
        return layout.map(\.frame)
    }

    struct StackItem {
        var position: PopupSettings.Position
        var style: AlertStyle
        var visualHeight: CGFloat
        var cardHeight: CGFloat
        var panelSize: CGSize { CGSize(width: AlertStyle.width + 2 * style.inset, height: cardHeight + style.inset) }
    }

    /// Top-down stack per position column, each popup `gap` below the visible height of the one above. Only the first
    /// popup of a column, if an Island, hugs the menu bar (and notch); a later Island is drawn detached.
    static func stackFrames(_ items: [StackItem], visible: CGRect, menuBarBottom: CGFloat) -> [(frame: CGRect, attached: Bool)] {
        var result = Array(repeating: (frame: CGRect.zero, attached: false), count: items.count)
        for position in PopupSettings.Position.allCases {
            let column = items.indices.filter { items[$0].position == position }
            guard let first = column.first else { continue }
            let attached = items[first].style == .island
            let top = attached ? menuBarBottom : visible.maxY - margin
            let offsets = stackOffsets(column.map { items[$0].visualHeight }, gap: gap, room: top - visible.minY)
            for (i, offset) in zip(column, offsets) {
                let item = items[i]
                let size = item.panelSize
                let x = position == .topRight ? visible.maxX - margin - AlertStyle.width - item.style.inset : visible.midX - size.width / 2
                result[i] = (CGRect(x: x, y: top - offset - size.height, width: size.width, height: size.height), attached && i == first)
            }
        }
        return result
    }

    /// Distance from the stack top for each popup. Clamps to the last fully-visible slot — beyond that, extra popups
    /// overlap the last slot instead of falling off the bottom of the screen.
    static func stackOffsets(_ heights: [CGFloat], gap: CGFloat, room: CGFloat) -> [CGFloat] {
        var next: CGFloat = 0
        var lastFit: CGFloat = 0
        return heights.map { height in
            if next == 0 || next + height + gap <= room { lastFit = next }
            next += height + gap
            return lastFit
        }
    }
}

struct PopupView: View {
    @ObservedObject var state: PopupState
    let perform: (PopupContent.Button) -> Void
    let relayout: () -> Void
    var forceOpen = false    // renders and Guide pictures: draw Capsule/Island open without hover or focus
    var forceOpaque = false  // renders of the Increase Contrast look

    @Environment(\.colorSchemeContrast) var contrast
    @Environment(\.accessibilityReduceTransparency) var reduceTransparency
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.self) var environment  // Island resolves its hues as dark

    var c: PopupContent { state.content }
    var signal: Color { Theme.color(c.accent) }
    var open: Bool { state.style.collapsed == nil || forceOpen || state.hovering || state.pinnedOpen || state.flashed != nil }
    var opaque: Bool { forceOpaque || contrast == .increased || reduceTransparency }

    /// State is symbol + word, never colour alone. Plugin popups and the flood notice have no priority word.
    var stateWord: String? { c.priority.map { PopupContent.priorityInfo($0).word } }
    var stateIcon: String { c.priority.map { PopupContent.priorityInfo($0).icon } ?? c.icon }
    /// The one filled button: Open, a plugin's prominent one, else Dismiss.
    var primaryButton: PopupContent.Button? { c.buttons.first { $0.style == .prominent } ?? c.buttons.first { $0.action == .dismiss } }

    var body: some View {
        Group {
            switch state.style {
            case .hairline: hairlineCard
            case .capsule: capsuleCard
            case .island: islandCard
            }
        }
        // Every link in the body goes through the same gate as every other open.
        .environment(\.openURL, OpenURLAction { url in
            if SafeOpen.isAllowed(url) { NSWorkspace.shared.open(url) }
            return .handled
        })
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(stateWord.map { "\($0), " } ?? "")\(c.header): \(c.title)")
        .padding(.horizontal, state.style.inset).padding(.bottom, state.style.inset)
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : .spring(duration: 0.3), value: open)
        .onChange(of: state.pinnedOpen) { relayout() }
    }

    @ViewBuilder
    func stateLabel(size: CGFloat, weight: Font.Weight) -> some View {
        if let word = stateWord {
            Label(word, systemImage: stateIcon).font(.system(size: size, weight: weight))
        } else {
            Image(systemName: stateIcon).font(.system(size: size, weight: weight))
        }
    }

    @ViewBuilder
    var time: some View {
        if let date = c.date {
            Text(date.formatted(date: .omitted, time: .shortened)).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    /// Blocks, tags, attachment and the button row: the part every style shows when open.
    func details(plain: Bool = false, skipPrimary: Bool = false, onSignal: Color = Theme.onSignal, signal: Color? = nil) -> some View {
        let signal = signal ?? self.signal
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(c.blocks.enumerated()), id: \.offset) { _, block in blockView(block, signal: signal) }
            if !c.tags.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(c.tags.enumerated()), id: \.offset) { _, tag in  // Pill's caption2 is under the popup's 11 pt minimum
                        Text(tag).font(.system(size: 11)).foregroundStyle(.secondary)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                    }
                }
            }
            if let attachment = c.attachment {
                if let url = attachment.url {
                    Link(destination: url) { Label(attachment.label, systemImage: "paperclip") }.font(Theme.meta)
                } else {
                    Label(attachment.label, systemImage: "paperclip").font(Theme.meta).foregroundStyle(.secondary)
                }
            }
            buttons(plain: plain, skipPrimary: skipPrimary, onSignal: onSignal, signal: signal)
                .padding(.leading, plain ? -8 : 0)
                .padding(.top, 2)
        }
    }

    @ViewBuilder
    private func blockView(_ block: PopupContent.Block, signal: Color) -> some View {
        switch block {
        case let .text(text, markdown):
            let long = text.count > 600 || text.split(separator: "\n", omittingEmptySubsequences: false).count > 8
            VStack(alignment: .leading, spacing: 4) {
                Group {
                    if markdown, let md = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                        Text(md)
                    } else {
                        Text(verbatim: text)
                    }
                }
                .font(Theme.body)
                .lineLimit(state.expanded ? nil : 8)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                if long {
                    Button(state.expanded ? "Show less" : "Show more") {
                        state.expanded.toggle()
                        DispatchQueue.main.async { relayout() }
                    }
                    .buttonStyle(.link).font(Theme.meta)
                }
            }
        case let .keyValue(rows):
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        Text(row.key).font(Theme.meta).foregroundStyle(.secondary)
                        Text(row.value).font(Theme.body).textSelection(.enabled)
                    }
                }
            }
        case let .progress(value, label):
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: min(max(value, 0), 1)).tint(signal)
                if let label { Text(label).font(Theme.meta).foregroundStyle(.secondary) }
            }
        case let .badge(text):
            Text(text).font(Theme.state).padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(signal.opacity(0.18)))
        }
    }

    /// `skipPrimary`: Capsule keeps its filled button in the top row instead.
    private func buttons(plain: Bool, skipPrimary: Bool, onSignal: Color, signal: Color) -> some View {
        let primary = skipPrimary ? primaryButton : nil
        let all = c.buttons.filter { $0.id != primary?.id }
        let dismiss = all.first { $0.action == .dismiss }
        let others = all.filter { $0.action != .dismiss }
        // The filled button always stays visible, first; the rest fold into a menu as the width requires.
        let first = others.filter { $0.style == .prominent }
        let rest = others.filter { $0.style != .prominent }
        func row(_ shown: [PopupContent.Button], _ overflow: [PopupContent.Button]) -> some View {
            buttonRow(shown: shown, overflow: overflow, dismiss: dismiss, plain: plain, onSignal: onSignal, signal: signal)
        }
        return ViewThatFits(in: .horizontal) {
            row(first + rest, [])
            row(first + rest.prefix(1), Array(rest.dropFirst(1)))
            row(first, rest)
            row([], others)
        }
    }

    private func buttonRow(shown: [PopupContent.Button], overflow: [PopupContent.Button], dismiss: PopupContent.Button?,
                           plain: Bool, onSignal: Color, signal: Color) -> some View {
        HStack(spacing: 8) {
            ForEach(shown) { b in button(b, plain: plain, onSignal: onSignal, signal: signal).fixedSize() }
            if !overflow.isEmpty {
                Menu("More") {
                    ForEach(overflow) { b in Button(b.label) { perform(b) } }
                }
                .menuStyle(.button)
                .buttonStyle(PopupButtonStyle(signal: signal, plain: plain, onSignal: onSignal))
                .fixedSize()
            }
            Spacer(minLength: 0)
            if let dismiss { button(dismiss, plain: plain, onSignal: onSignal, signal: signal).fixedSize() }
        }
    }

    func button(_ b: PopupContent.Button, plain: Bool = false, onSignal: Color = Theme.onSignal, signal: Color? = nil) -> some View {
        let text = state.flashed == b.id ? (b.id == "copy" ? "Copied ✓" : "Done ✓") : state.failed == b.id ? "Failed ✗" : b.label
        // Sender-defined buttons carry a glyph (↗ opens a link, ⇄ sends a request) and show their host on hover.
        let glyph: String? = b.senderHost == nil ? nil : { if case .http = b.action { "arrow.left.arrow.right" } else { "arrow.up.right" } }()
        let prominent = b.style == .prominent
        // .destructive keeps a .primary label: the critical hue on the soft fill is under 4.5:1; the label carries it.
        let fill = signal ?? self.signal
        return Button { perform(b) } label: {
            if let glyph { Label(text, systemImage: glyph) } else { Text(text) }
        }
        .buttonStyle(PopupButtonStyle(signal: fill, prominent: prominent, plain: plain, onSignal: onSignal))
        .help(b.senderHost.map { "From the message: \($0)" } ?? "")
        .accessibilityLabel(b.senderHost.map { "\(b.label), link to \($0)" } ?? b.label)
    }
}

/// One button look for the whole popup (MeetAlert SignalButtonStyle). `prominent` fills with the accent hue (exactly one
/// per popup); the rest have a soft fill and no outline. `plain` (Hairline): flat text buttons, the filled one a rounded
/// rectangle. Custom on purpose: this app is never active and the panel is not key until clicked, so system
/// `.borderedProminent` buttons would render in their gray inactive look and lose the hue.
struct PopupButtonStyle: ButtonStyle {
    var signal: Color
    var prominent = false
    var plain = false
    var onSignal: Color = Theme.onSignal  // Island passes the dark-resolved one

    func makeBody(configuration: Configuration) -> some View {
        StyledBody(cfg: configuration, signal: signal, prominent: prominent, plain: plain, onSignal: onSignal)
    }

    private struct StyledBody: View {
        let cfg: Configuration
        let signal: Color
        let prominent: Bool
        let plain: Bool
        let onSignal: Color
        @State private var hover = false
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let shape = plain ? AnyShape(RoundedRectangle(cornerRadius: 6, style: .continuous)) : AnyShape(Capsule())
            let soft = plain ? (hover ? 0.08 : 0) : (hover ? 0.14 : 0.08)
            cfg.label
                .font(plain ? .system(size: 13, weight: prominent ? .semibold : .medium) : Theme.button)
                .lineLimit(1)
                .padding(.horizontal, plain ? (prominent ? 12 : 8) : 14)
                .frame(height: plain ? 28 : 32)
                .foregroundStyle(prominent ? AnyShapeStyle(onSignal) : AnyShapeStyle(.primary))
                .background(shape.fill(prominent ? AnyShapeStyle(signal) : AnyShapeStyle(Color.primary.opacity(soft))))
                // No outline (Roy): soft fill only; an edge under Increase Contrast so it still reads as a button.
                .overlay(shape.stroke(contrast == .increased && !prominent ? Color.primary : .clear, lineWidth: 1.5))
                // Hover never brightens the filled button: white on a lighter fill fell to ~4.1:1.
                .opacity(prominent && hover ? 0.92 : 1)
                .scaleEffect(cfg.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: hover)
                .contentShape(shape)
                .onHover { hover = $0 }
        }
    }
}

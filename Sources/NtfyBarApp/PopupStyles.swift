import AppKit
import NtfyBarCore
import SwiftUI

/// Per-style geometry (MeetAlert AlertPanel). Capsule and Island keep a fixed, always-open panel frame plus a
/// transparent inset for the SwiftUI shadow; the visible shape changes inside it. The window server passes clicks
/// through fully transparent pixels, so the empty area never blocks what is below. Never set `ignoresMouseEvents`:
/// setting it, even to false, turns that per-pixel pass-through off.
extension AlertStyle {
    static let width: CGFloat = 520

    /// Visible size while closed; nil = always open.
    var collapsed: CGSize? {
        switch self {
        case .hairline: nil
        case .capsule: CGSize(width: Self.width, height: 48)
        case .island: CGSize(width: 420, height: 40)  // wide enough for the title (Roy)
        }
    }

    var inset: CGFloat { collapsed == nil ? 0 : 28 }  // sides and bottom; the top edge stays put
}

/// The three popup looks (Settings › General › Popup style, one per priority case). Same content, colours and buttons
/// in each; only the shape and type change. Capsule and Island lay out open at all times and show only their top row
/// until pointed at or clicked, so the measured height never changes and hover is never the only way in.
extension PopupView {
    // MARK: Hairline

    var hairlineCard: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                stateLabel(size: 12, weight: .medium).foregroundStyle(signal)
                Text(c.header).font(Theme.meta).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                time
            }
            Text(c.title).font(.system(size: 15, weight: .medium)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            details(plain: true)
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 10)
        .frame(width: AlertStyle.width, alignment: .topLeading)
        .background(surface(shape, edge: Color.secondary.opacity(0.35)))
        .clipShape(shape)
        .modifier(HoverOpen(state: state, shape: shape))
    }

    // MARK: Capsule

    var capsuleCard: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let size = AlertStyle.capsule.collapsed!
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Text(Image(systemName: stateIcon)).font(.system(size: 15, weight: .semibold))
                    if let word = stateWord {
                        Text(word.uppercased()).font(.system(size: 11, weight: .semibold, design: .rounded)).tracking(0.9)
                    }
                }
                .foregroundStyle(signal)
                .fixedSize()
                // Open, a long title gets a second line; the row keeps its height, so the measured size never changes.
                Text(c.title).font(.system(size: 13, weight: .semibold)).lineLimit(open ? 2 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                topButtons
            }
            .frame(height: size.height)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(c.header).lineLimit(1)
                    Spacer(minLength: 0)
                    time
                }
                .font(Theme.meta).foregroundStyle(.secondary)
                details(skipPrimary: true)
            }
            .padding(.bottom, 12)
            .opacity(open ? 1 : 0)
            .allowsHitTesting(open)
            .accessibilityHidden(!open)
        }
        .padding(.leading, 16).padding(.trailing, 10)
        .frame(width: AlertStyle.width, alignment: .topLeading)
        .background(alignment: .top) {
            surface(shape, edge: Color.primary.opacity(0.12))  // neutral hairline, never the signal hue
                .frame(height: open ? nil : size.height)
        }
        // Clip to what is drawn (the material's layer is rectangular), then shadow that.
        .clipShape(VisibleShape(size: open ? nil : size, radius: 24))
        .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
        .modifier(HoverOpen(state: state, shape: VisibleShape(size: open ? nil : size, radius: 24)))
    }

    /// Capsule top row, both states: the one filled button stays put when the pill opens, so the pointer never loses
    /// it; "…" holds every other button while closed and keeps its slot (hidden) when open, where the full row takes over.
    private var topButtons: some View {
        let primary = primaryButton
        let rest = c.buttons.filter { $0.id != primary?.id }
        return HStack(spacing: 6) {
            if let primary { button(primary) }
            if !rest.isEmpty {
                Menu {
                    ForEach(rest) { b in Button(b.label) { perform(b) } }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(PopupButtonStyle(signal: signal))
                .fixedSize()
                .accessibilityLabel("More Actions")
                .help("More actions")
                .opacity(open ? 0 : 1)
                .disabled(open)
                .accessibilityHidden(open)
            }
        }
        .fixedSize()
    }

    // MARK: Island

    var islandCard: some View {
        let size = AlertStyle.island.collapsed!
        let radius: CGFloat = open ? 22 : 20
        let top: CGFloat = state.attached ? 0 : radius
        let shape = UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: radius,
                                           bottomTrailingRadius: radius, topTrailingRadius: top, style: .continuous)
        // Theme colours tint with the window's appearance, not the view's dark override: resolve them as dark.
        var dark = environment
        dark.colorScheme = .dark
        let signal = Color(self.signal.resolve(in: dark))
        let onSignal = Color(Theme.onSignal.resolve(in: dark))
        let sidePad = open ? 22 : 18 + (AlertStyle.width - size.width) / 2
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                // Inside Text: a bare Image tints with the window's appearance, not the dark override.
                Text(Image(systemName: stateIcon)).font(.system(size: 14, weight: .semibold)).foregroundStyle(signal)
                if let word = stateWord {
                    Text(word).font(.system(size: 13, weight: .semibold)).foregroundStyle(signal).fixedSize()
                }
                if open {  // open, the title has its own line below
                    Text(c.header).font(Theme.meta).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text(c.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                }
                Spacer(minLength: 8)
                time
            }
            .frame(height: 22)
            .padding(.horizontal, sidePad)
            VStack(alignment: .leading, spacing: 8) {
                Text(c.title).font(.system(size: 15, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                details(onSignal: onSignal, signal: signal)
            }
            .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 16)
            .opacity(open ? 1 : 0)
            .allowsHitTesting(open)
            .accessibilityHidden(!open)
        }
        .padding(.top, 9)
        .frame(width: AlertStyle.width, alignment: .topLeading)
        .background(alignment: .top) {
            shape.fill(Color.black)
                .overlay { if opaque { shape.strokeBorder(Color.white, lineWidth: 2) } }
                .frame(width: open ? nil : size.width, height: open ? nil : size.height)
        }
        // Nothing paints outside the drawn shape (clicks pass through there), then shadow that.
        .mask(alignment: .top) { shape.frame(width: open ? nil : size.width, height: open ? nil : size.height) }
        .shadow(color: .black.opacity(0.45), radius: 14, y: 8)
        // Always dark, set in the view (not panel.appearance) so offscreen renders match too.
        .environment(\.colorScheme, .dark)
        .modifier(HoverOpen(state: state, shape: VisibleShape(size: open ? nil : size, radius: radius)))
    }

    // MARK: Shared

    /// Glass surface (Theme.ink over material); opaque with a 2 pt edge under Increase Contrast or Reduce Transparency.
    func surface<S: InsettableShape>(_ shape: S, edge: Color) -> some View {
        ZStack {
            if opaque {
                shape.fill(Color(nsColor: .windowBackgroundColor))
            } else {
                shape.fill(.regularMaterial)
                shape.fill(Theme.ink)
            }
        }
        .clipShape(shape)  // the material's backing view is rectangular: keep it out of the rounded corners
        .overlay(shape.strokeBorder(opaque ? AnyShapeStyle(.primary) : AnyShapeStyle(edge), lineWidth: opaque ? 2 : Theme.strokeWidth))
    }
}

/// The part of the card that is drawn: `size` centred at the top, or everything when nil. Hover and clicks only count there.
struct VisibleShape: Shape {
    var size: CGSize?
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        guard let size else { return Path(roundedRect: rect, cornerRadius: radius, style: .continuous) }
        return Path(roundedRect: CGRect(x: rect.midX - size.width / 2, y: rect.minY, width: size.width, height: size.height),
                    cornerRadius: radius, style: .continuous)
    }
}

/// Hover opens a compact popup, brings it to the front of the stack and pauses its timeout; it ends 0.3 s after the
/// pointer leaves, so a pass across the edge doesn't flicker it. Only the drawn shape counts: the card is laid out open,
/// so its frame also covers the empty area below a closed popup, where the next popup in the stack sits.
struct HoverOpen<S: Shape>: ViewModifier {
    let state: PopupState
    let shape: S
    @State private var size: CGSize = .zero
    @State private var inside = false

    func body(content: Content) -> some View {
        content
            .contentShape(shape)
            .background(GeometryReader { g in
                Color.clear.onAppear { size = g.size }.onChange(of: g.size) { _, new in size = new }
            })
            .onContinuousHover { phase in
                switch phase {
                case let .active(location): set(shape.path(in: CGRect(origin: .zero, size: size)).contains(location))
                case .ended: set(false)
                }
            }
    }

    private func set(_ now: Bool) {
        guard now != inside else { return }
        inside = now
        state.hoverGeneration += 1
        if now {
            state.hovering = true
            state.raise()
        } else {
            let mine = state.hoverGeneration
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                if state.hoverGeneration == mine { state.hovering = false }
            }
        }
    }
}

/// Made-up messages, one per case, for Settings › Preview, the Guide pictures and the review renders. Fixed date,
/// example.com only, built through the real `PopupContent.forMessage`.
enum PopupFixtures {
    static let date: TimeInterval = 1_796_000_000

    static func message(_ label: String, title: String, body: String, priority: Int, click: String? = nil,
                        actions: [NtfyAction]? = nil, tags: [String]? = nil, attachment: NtfyAttachment? = nil,
                        markdown: Bool = false) -> PopupContent {
        let n = NtfyMessage(id: "fixture-\(priority)-\(title.count)", time: Int64(date), topic: "ntfybar-fixture", title: title,
                            message: body, priority: priority, tags: tags, click: click, actions: actions,
                            attachment: attachment, contentType: markdown ? "text/markdown" : nil)
        let m = Message(topicId: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, ntfy: n,
                        receivedAt: Date(timeIntervalSince1970: date), isCatchUp: false, raw: "{}")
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
}

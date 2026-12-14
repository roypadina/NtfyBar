import AppKit
import SwiftUI

// Popup kit, part 2 of 2 (with PopupTheme.swift): the SHAPES. App-neutral on purpose: no app types and no colour or
// font of its own; everything visual is a `PopupTheme` token from the environment. The host supplies `PopupShape`, a
// CaseIterable enum with these cases (a typealias to the style enum its config stores).
// A new shape = one enum case + its geometry below + one view + its line in `PopupCardView.body`.

/// Per-shape geometry. Capsule and Island keep a fixed, always-open panel frame plus a transparent inset for their
/// shadow; the visible shape changes inside it. The window server passes clicks through fully transparent pixels, so the
/// empty area never blocks what is below. Never set `ignoresMouseEvents` on the panel: even `false` turns that off.
extension PopupShape {
    static let width: CGFloat = 520
    /// Thread's feed scrolls past this.
    static let threadMaxHeight: CGFloat = 560

    /// Visible size while closed; nil = always open.
    var collapsed: CGSize? {
        switch self {
        case .hairline, .thread: nil
        case .capsule: CGSize(width: Self.width, height: 48)
        case .island: CGSize(width: 420, height: 40)  // wide enough for the title (Roy)
        }
    }

    var inset: CGFloat { collapsed == nil ? 0 : 28 }  // sides and bottom; the top edge stays put
}

/// What a popup says, in app-neutral terms. The host maps its own model to this.
struct PopupCard: Identifiable {
    struct Action: Identifiable {
        var id: String
        var label: String
        var systemImage: String? = nil
        var prominent = false    // the one filled button
        var isDismiss = false    // last, on the right; Thread's × replaces it
        var help = ""
        var accessibilityLabel: String? = nil
        var disabled = false     // "Dismiss All" skips it
        var perform: () -> Void
    }

    var id: String
    var title: String
    var meta: String           // source line, e.g. the topic
    var group = ""             // Thread groups cards by this (e.g. a topic id) under a `meta` header
    var trailing: String?      // a time, a countdown or a badge
    var stateWord: String?
    var stateSymbol: String
    var level: PopupLevel
    var close: Action? = nil   // the block row's ✕ and "Dismiss All": its own dismiss (nil: none)
    var actions: [Action]

    /// The filled button, kept in Capsule's top row.
    var primary: Action? { actions.first { $0.prominent } ?? actions.first { $0.isDismiss } }
}

/// Several pop-ups at once, as ONE card: a header, one accordion row per `rows` card (newest first, at most `maxRows`,
/// then `more`), then every other card as Thread bubbles. Grows downward from the panel's fixed top; past `maxHeight` it
/// scrolls under the pinned header. A click on a row toggles it in place (PullPing's Digest runs the row's primary
/// instead: here the row's buttons do that). Hover never changes its size.
struct PopupBlock {
    static let maxRows = 5

    var header: String
    var rows: [Int]                 // indices into the cards, oldest first
    var open: Set<String>           // card ids drawn open
    var alwaysOpen = false          // every row open, no chevron
    var more: String? = nil         // "+2 more · 1 urgent"; nil when every row shows
    var moreHelp = ""               // where `onMore` goes, e.g. "Open History"
    var maxHeight: CGFloat = .infinity
    var onMore: () -> Void = {}
    var onToggle: (String) -> Void = { _ in }

    /// Rows drawn (newest first, at most `maxRows`) and the ones left for `more`.
    static func split(_ rows: [Int]) -> (shown: [Int], hidden: [Int]) {
        let newest = Array(rows.reversed())
        return (Array(newest.prefix(maxRows)), Array(newest.dropFirst(maxRows)))
    }

    /// A click on row `id`. An open row closes. A closed row opens and closes the other rows a click opened; rows opened
    /// for the user (`auto`: urgent, the only row) close only by their own click.
    static func toggled(_ id: String, clicked: Set<String>, auto: Set<String>) -> (clicked: Set<String>, auto: Set<String>) {
        if clicked.contains(id) || auto.contains(id) { return (clicked.subtracting([id]), auto.subtracting([id])) }
        return ([id], auto)
    }
}

/// One popup in `shape`. Hairline, Capsule and Island show the newest card; Thread shows every card as a bubble, grouped. Capsule and Island are always laid out open and show only their top row until `open`, so the measured height
/// never changes. `details` draws a card's body (text, rows, tags, attachment) in the level's signal colour.
struct PopupCardView<Details: View>: View {
    let shape: PopupShape
    let cards: [PopupCard]
    var open = true
    var attached = false       // Island only: hugs the menu bar (flat top)
    var forceOpaque = false
    /// Pointer entered or left the drawn shape (leaving is reported 0.3 s late, so passing the edge doesn't flicker).
    var onHover: (Bool) -> Void = { _ in }
    /// Thread's × (dismiss every message).
    var onClose: () -> Void = {}
    /// Set: draw the group block instead of `shape`.
    var block: PopupBlock? = nil
    @ViewBuilder var details: (_ index: Int, _ signal: Color) -> Details

    /// "Dismiss All": every card's `close`, the ones that can't be dismissed right now (disabled) left alone.
    static func dismissAll(_ cards: [PopupCard]) {
        for card in cards { if let close = card.close, !close.disabled { close.perform() } }
    }

    @Environment(\.popupTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.self) private var environment

    private var isOpen: Bool { shape.collapsed == nil || open }
    private var opaque: Bool { forceOpaque || contrast == .increased || reduceTransparency }
    private var newest: Int { cards.count - 1 }
    private var card: PopupCard { cards[newest] }

    var body: some View {
        if cards.isEmpty {
            EmptyView()
        } else if let block {
            blockCard(block)
        } else {
            switch shape {
            case .hairline: hairline
            case .capsule: capsule
            case .island: island
            case .thread: thread
            }
        }
    }

    // MARK: Hairline

    private var hairline: some View {
        let shape = RoundedRectangle(cornerRadius: theme.hairlineRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PopupSourceTag()
                PopupSourceTag.dot(12)
                stateLabel(theme.stateFont).foregroundStyle(theme.signal(card.level)).fixedSize()
                Text(card.meta).font(theme.metaFont).foregroundStyle(theme.secondaryInk).lineLimit(1)
                Spacer(minLength: 0)
                trailing(card)
            }
            Text(card.title).font(theme.titleFont).foregroundStyle(theme.ink).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            details(newest, theme.signal(card.level))
            actionRow(card, plain: true).padding(.leading, -8).padding(.top, 2)
        }
        .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 10)
        .frame(width: PopupShape.width, alignment: .topLeading)
        .background(surface(shape, edge: theme.stroke))
        .clipShape(shape)
        .modifier(HoverOpen(shape: shape, onChange: onHover))
    }

    // MARK: Capsule

    private var capsule: some View {
        let size = PopupShape.capsule.collapsed!
        let visible = VisibleShape(size: isOpen ? nil : size, radius: theme.capsuleRadius)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                PopupSourceTag()
                PopupSourceTag.divider(22)
                HStack(spacing: 7) {
                    Text(Image(systemName: card.stateSymbol)).font(theme.capsuleSymbolFont)
                    if let word = card.stateWord { Text(word.uppercased()).font(theme.wordFont).tracking(0.9) }
                }
                .foregroundStyle(theme.signal(card.level))
                .fixedSize()
                // Open, a long title gets a second line; the row keeps its height, so the measured size never changes.
                Text(card.title).font(theme.compactTitleFont).foregroundStyle(theme.ink).lineLimit(isOpen ? 2 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                topButtons
            }
            .frame(height: size.height)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(card.meta).font(theme.metaFont).foregroundStyle(theme.secondaryInk).lineLimit(1)
                    Spacer(minLength: 0)
                    trailing(card)
                }
                details(newest, theme.signal(card.level))
                actionRow(card, skipPrimary: true).padding(.top, 2)
            }
            .padding(.bottom, 12)
            .opacity(isOpen ? 1 : 0)
            .allowsHitTesting(isOpen)
            .accessibilityHidden(!isOpen)
        }
        .padding(.leading, 16).padding(.trailing, 10)
        .frame(width: PopupShape.width, alignment: .topLeading)
        .background(alignment: .top) {
            surface(RoundedRectangle(cornerRadius: theme.capsuleRadius, style: .continuous), edge: theme.compactStroke)
                .frame(height: isOpen ? nil : size.height)
        }
        // Clip to what is drawn (the material's layer is rectangular), then shadow that.
        .clipShape(visible)
        .shadow(color: theme.shadow, radius: 14, y: 8)
        .modifier(HoverOpen(shape: visible, onChange: onHover))
    }

    /// Capsule top row, both states: the filled button stays put when the pill opens, so the pointer never loses it;
    /// "…" holds every other action while closed and keeps its slot (hidden) when open, where the full row takes over.
    private var topButtons: some View {
        let primary = card.primary
        let rest = card.actions.filter { $0.id != primary?.id }
        return HStack(spacing: 6) {
            if let primary { actionButton(primary, level: card.level) }
            if !rest.isEmpty {
                Menu {
                    ForEach(rest) { a in Button(a.label, action: a.perform) }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(PopupButtonStyle(level: card.level))
                .fixedSize()
                .accessibilityLabel("More Actions")
                .help("More actions")
                .opacity(isOpen ? 0 : 1)
                .disabled(isOpen)
                .accessibilityHidden(isOpen)
            }
        }
        .fixedSize()
    }

    // MARK: Island

    private var island: some View {
        let size = PopupShape.island.collapsed!
        // Theme colours tint with the window's appearance, not the view's dark override: resolve them as dark.
        var dark = environment
        dark.colorScheme = .dark
        let t = theme.resolved(in: dark)
        let radius = isOpen ? t.islandOpenRadius : t.islandRadius
        let top: CGFloat = attached ? 0 : radius
        let shape = UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: radius,
                                           bottomTrailingRadius: radius, topTrailingRadius: top, style: .continuous)
        let sidePad = isOpen ? 22 : 18 + (PopupShape.width - size.width) / 2
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                PopupSourceTag()
                PopupSourceTag.dot(13)
                // Inside Text: a bare Image tints with the window's appearance, not the dark override.
                Text(Image(systemName: card.stateSymbol)).font(t.islandSymbolFont).foregroundStyle(t.signal(card.level))
                if let word = card.stateWord {
                    Text(word).font(t.compactTitleFont).foregroundStyle(t.signal(card.level)).fixedSize()
                }
                if isOpen {  // open, the title has its own line below
                    Text(card.meta).font(t.metaFont).foregroundStyle(t.secondaryInk).lineLimit(1)
                } else {
                    Text(card.title).font(t.compactTitleFont).foregroundStyle(t.islandInk).lineLimit(1)
                }
                Spacer(minLength: 8)
                trailing(card)
            }
            .frame(height: 22)
            .padding(.horizontal, sidePad)
            VStack(alignment: .leading, spacing: 8) {
                Text(card.title).font(t.openTitleFont).foregroundStyle(t.islandInk).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                details(newest, t.signal(card.level))
                actionRow(card).padding(.top, 2)
            }
            .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 16)
            .opacity(isOpen ? 1 : 0)
            .allowsHitTesting(isOpen)
            .accessibilityHidden(!isOpen)
        }
        .padding(.top, 9)
        .frame(width: PopupShape.width, alignment: .topLeading)
        .environment(\.popupTheme, t)
        .background(alignment: .top) {
            shape.fill(t.islandFill)
                .overlay { if opaque { shape.strokeBorder(t.islandInk, lineWidth: 2) } }
                .frame(width: isOpen ? nil : size.width, height: isOpen ? nil : size.height)
        }
        // Nothing paints outside the drawn shape (clicks pass through there), then shadow that.
        .mask(alignment: .top) { shape.frame(width: isOpen ? nil : size.width, height: isOpen ? nil : size.height) }
        .shadow(color: t.islandShadow, radius: 14, y: 8)
        // Always dark, set in the view (not panel.appearance) so offscreen renders match too.
        .environment(\.colorScheme, .dark)
        .modifier(HoverOpen(shape: VisibleShape(size: isOpen ? nil : size, radius: radius), onChange: onHover))
    }

    // MARK: Thread

    /// One panel for every Thread message, grouped by `group` under a topic header, as chat bubbles, newest first all
    /// the way through. Past `threadMaxHeight` the feed scrolls, pinned to the top (the newest); × (dismiss everything)
    /// stays put at the top right.
    private var thread: some View {
        let shape = RoundedRectangle(cornerRadius: theme.hairlineRadius, style: .continuous)
        let feed = threadFeed(Self.threadGroups(cards), tag: true).padding(.top, 4).padding(.bottom, 10)
        return ViewThatFits(in: .vertical) {
            feed
            ScrollView { feed }.defaultScrollAnchor(.top)
        }
        .frame(width: PopupShape.width, alignment: .topLeading)
        .frame(maxHeight: PopupShape.threadMaxHeight, alignment: .top)
        .overlay(alignment: .topTrailing) { closeButton.padding(.top, 4).padding(.trailing, 8) }
        .background(surface(shape, edge: theme.stroke))
        .clipShape(shape)
        .modifier(HoverOpen(shape: shape, onChange: onHover))
    }

    /// × at the top right: dismiss every message.
    private var closeButton: some View {
        Button(action: onClose) { Image(systemName: "xmark") }
            .buttonStyle(PopupButtonStyle(level: card.level, plain: true))
            .help("Dismiss all")
            .accessibilityLabel(cards.count == 1 ? "Dismiss" : "Dismiss All")
    }

    /// Topic groups of bubbles (the Thread's body; the block's lower part).
    private func threadFeed(_ groups: [ThreadGroup], tag: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { n, group in
                VStack(alignment: .leading, spacing: 6) {
                    if n > 0 { Rectangle().fill(theme.stroke).frame(height: theme.strokeWidth).padding(.bottom, 4) }
                    HStack(spacing: 7) {
                        if tag && n == 0 {
                            PopupSourceTag()
                            PopupSourceTag.divider(14)
                        }
                        Image(systemName: "tray").font(theme.stateFont).foregroundStyle(theme.secondaryInk)
                        Text(cards[group.indices[0]].meta).font(theme.topicFont).foregroundStyle(theme.ink).lineLimit(1)
                        Text("· \(group.indices.count) message\(group.indices.count == 1 ? "" : "s")")
                            .font(theme.stateFont).foregroundStyle(theme.secondaryInk)
                    }
                    .padding(.leading, 15).padding(.trailing, 44)
                    .frame(height: 28)
                    .accessibilityAddTraits(.isHeader)
                    ForEach(group.indices, id: \.self) { i in bubble(i, cards[i]) }
                }
                .padding(.top, n > 0 ? 10 : 0)
            }
        }
    }

    struct ThreadGroup: Identifiable {
        let id: String
        var indices: [Int]
    }

    /// Cards by `group`, newest first: the group with the newest card on top, and newest first inside each group.
    /// `only`: just these indices (the block's bubbles).
    static func threadGroups(_ cards: [PopupCard], only: [Int]? = nil) -> [ThreadGroup] {
        var groups: [ThreadGroup] = []
        for i in only ?? Array(cards.indices) {
            let c = cards[i]
            if let g = groups.firstIndex(where: { $0.id == c.group }) { groups[g].indices.append(i) } else { groups.append(ThreadGroup(id: c.group, indices: [i])) }
        }
        return groups.sorted { $0.indices.last! > $1.indices.last! }.map { ThreadGroup(id: $0.id, indices: $0.indices.reversed()) }
    }

    private func bubble(_ i: Int, _ c: PopupCard) -> some View {
        let rest = c.actions.contains { !$0.isDismiss }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                if let word = c.stateWord {
                    Text(Image(systemName: c.stateSymbol)).foregroundStyle(theme.signal(c.level))
                    Text(word).foregroundStyle(theme.ink)
                }
                if let time = c.trailing { Text(time).foregroundStyle(theme.secondaryInk) }
            }
            .font(theme.smallFont)
            Text(c.title).font(theme.compactTitleFont).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            details(i, theme.signal(c.level))
            if rest { actionRow(c, compact: true, skipDismiss: true).padding(.top, 4) }
        }
        .padding(.horizontal, 11).padding(.top, 8).padding(.bottom, 9)
        .frame(maxWidth: 440, alignment: .leading)
        .background(UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: theme.bubbleRadius,
                                           bottomTrailingRadius: theme.bubbleRadius, topTrailingRadius: theme.bubbleRadius,
                                           style: .continuous).fill(theme.softFill.opacity(0.06)))
        .padding(.leading, 15).padding(.trailing, 14)
        .accessibilityElement(children: .contain)
    }

    // MARK: Block

    private func blockCard(_ b: PopupBlock) -> some View {
        let shape = RoundedRectangle(cornerRadius: theme.hairlineRadius, style: .continuous)
        let (shown, _) = PopupBlock.split(b.rows)
        let bubbles = cards.indices.filter { !b.rows.contains($0) }
        let list = VStack(alignment: .leading, spacing: 0) {
            ForEach(shown, id: \.self) { i in
                divider
                blockRow(i, b)
            }
            if let more = b.more {
                divider
                Button(more, action: b.onMore)
                    .buttonStyle(PopupButtonStyle(level: card.level, plain: true))
                    .help(b.moreHelp)
                    .accessibilityHint(b.moreHelp)
                    .padding(.leading, 7).frame(height: 36)
            }
            if !bubbles.isEmpty {
                divider
                threadFeed(Self.threadGroups(cards, only: bubbles)).padding(.top, 6).padding(.bottom, 10)
            }
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                PopupSourceTag()
                PopupSourceTag.dot(13)
                Image(systemName: "square.stack").font(theme.stateFont).foregroundStyle(theme.secondaryInk).accessibilityHidden(true)
                Text(b.header).font(theme.compactTitleFont).foregroundStyle(theme.ink).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button("Dismiss All", action: onClose)
                    .buttonStyle(PopupButtonStyle(level: card.level, plain: true))
                    .help("Dismiss every message")
            }
            .padding(.leading, 15).padding(.trailing, 8)
            .frame(height: 38)
            // The header stays put; past `maxHeight` the rows scroll under it.
            ViewThatFits(in: .vertical) {
                list
                ScrollView { list }.defaultScrollAnchor(.top)
            }
        }
        .frame(width: PopupShape.width, alignment: .topLeading)
        .frame(maxHeight: b.maxHeight, alignment: .top)
        .background(surface(shape, edge: theme.stroke))
        .clipShape(shape)
        .modifier(HoverOpen(shape: shape, onChange: onHover))
    }

    private var divider: some View {
        Rectangle().fill(contrast == .increased ? theme.contrastStroke : theme.stroke).frame(height: theme.strokeWidth)
    }

    /// One row: chevron, symbol + state word, title, time and, closed, the primary button plus "…" for the rest. Open:
    /// the topic, the body and every button. Clicking the title part toggles it.
    private func blockRow(_ i: Int, _ b: PopupBlock) -> some View {
        let c = cards[i]
        let open = b.alwaysOpen || b.open.contains(c.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                // Always expanded: a plain label (a disabled button would dim the title under 4.5:1).
                if b.alwaysOpen {
                    rowLabel(c, open: true, chevron: false)
                        .accessibilityElement(children: .combine)
                } else {
                    Button { b.onToggle(c.id) } label: { rowLabel(c, open: open, chevron: true) }
                        .buttonStyle(.plain)
                        .accessibilityLabel([c.stateWord, c.title, c.meta].compactMap { $0 }.joined(separator: ", "))
                        .accessibilityValue(open ? "Expanded" : "Collapsed")
                        .accessibilityHint(open ? "Hides the message" : "Shows the message and its buttons")
                }
                trailing(c)
                if !open { rowButtons(c) }
                if let close = c.close {  // the ✕ stays in the top line, open or closed
                    Button(action: close.perform) { Label("Dismiss \(c.title)", systemImage: "xmark") }
                        .labelStyle(.iconOnly)
                        .buttonStyle(PopupButtonStyle(level: c.level, plain: true, compact: true))
                        .disabled(close.disabled)
                        .help(close.help)
                }
            }
            .frame(minHeight: 36)
            if open {
                VStack(alignment: .leading, spacing: 8) {
                    Text(c.meta).font(theme.metaFont).foregroundStyle(theme.secondaryInk).lineLimit(1)
                    details(i, theme.signal(c.level))
                    actionRow(c, compact: true, skipDismiss: c.close != nil).padding(.top, 2)
                }
                .padding(.leading, b.alwaysOpen ? 0 : 19)
                .padding(.bottom, 10)
            }
        }
        .padding(.leading, 15).padding(.trailing, 10)
        .accessibilityElement(children: .contain)
    }

    private func rowLabel(_ c: PopupCard, open: Bool, chevron: Bool) -> some View {
                    HStack(spacing: 7) {
                        if chevron {
                            Image(systemName: open ? "chevron.down" : "chevron.right").font(theme.smallFont)
                                .foregroundStyle(theme.secondaryInk).frame(width: 12)
                        }
                        Text(Image(systemName: c.stateSymbol)).font(theme.stateFont).foregroundStyle(theme.signal(c.level))
                        if let word = c.stateWord { Text(word).font(theme.stateFont).foregroundStyle(theme.signal(c.level)).fixedSize() }
                        Text(c.title).font(theme.compactTitleFont).foregroundStyle(theme.ink).lineLimit(open ? 3 : 1)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
    }

    /// A closed row's buttons: its primary (unfilled: one row is not the whole card) and "…" with the rest; Dismiss is the ✕.
    private func rowButtons(_ c: PopupCard) -> some View {
        let actions = c.actions.filter { !$0.isDismiss }
        var primary = actions.first { $0.prominent } ?? actions.first
        let rest = actions.filter { $0.id != primary?.id }
        primary?.prominent = false
        return HStack(spacing: 6) {
            if let primary { actionButton(primary, level: c.level, compact: true) }
            if !rest.isEmpty {
                Menu {
                    ForEach(rest) { a in Button(a.label, action: a.perform) }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(PopupButtonStyle(level: c.level, compact: true))
                .fixedSize()
                .accessibilityLabel("More Actions")
                .help("More actions")
            }
        }
        .fixedSize()
    }

    // MARK: Shared

    @ViewBuilder
    private func stateLabel(_ font: Font) -> some View {
        if let word = card.stateWord {
            Label(word, systemImage: card.stateSymbol).font(font)
        } else {
            Image(systemName: card.stateSymbol).font(font)
        }
    }

    @ViewBuilder
    private func trailing(_ c: PopupCard) -> some View {
        if let text = c.trailing { TrailingText(text: text) }
    }

    /// Glass surface (tint over material); opaque with a 2 pt edge under Increase Contrast or Reduce Transparency.
    private func surface<S: InsettableShape>(_ shape: S, edge: Color) -> some View {
        ZStack {
            if opaque {
                shape.fill(theme.opaqueSurface)
            } else {
                shape.fill(theme.material)
                shape.fill(theme.surfaceTint)
            }
        }
        .clipShape(shape)  // the material's backing view is rectangular: keep it out of the rounded corners
        .overlay(shape.strokeBorder(opaque ? theme.contrastStroke : edge, lineWidth: opaque ? 2 : theme.strokeWidth))
    }

    /// The full button row: the filled button first, the rest folding into "More" as the width requires, dismiss on the
    /// right. `skipPrimary`: Capsule keeps its filled button in the top row. `skipDismiss`: Thread's × replaces it.
    private func actionRow(_ c: PopupCard, plain: Bool = false, compact: Bool = false, skipPrimary: Bool = false,
                           skipDismiss: Bool = false) -> some View {
        let primary = skipPrimary ? c.primary : nil
        let all = c.actions.filter { $0.id != primary?.id }
        let dismiss = skipDismiss ? nil : all.first { $0.isDismiss }
        let others = all.filter { !$0.isDismiss }
        let first = others.filter(\.prominent)
        let rest = others.filter { !$0.prominent }
        func row(_ shown: [PopupCard.Action], _ overflow: [PopupCard.Action]) -> some View {
            HStack(spacing: 8) {
                ForEach(shown) { a in actionButton(a, level: c.level, plain: plain, compact: compact).fixedSize() }
                if !overflow.isEmpty {
                    Menu("More") {
                        ForEach(overflow) { a in Button(a.label, action: a.perform) }
                    }
                    .menuStyle(.button)
                    .buttonStyle(PopupButtonStyle(level: c.level, plain: plain, compact: compact))
                    .fixedSize()
                }
                Spacer(minLength: 0)
                if let dismiss { actionButton(dismiss, level: c.level, plain: plain, compact: compact).fixedSize() }
            }
        }
        return ViewThatFits(in: .horizontal) {
            row(first + rest, [])
            row(first + rest.prefix(1), Array(rest.dropFirst(1)))
            row(first, rest)
            row([], others)
        }
    }

    private func actionButton(_ a: PopupCard.Action, level: PopupLevel, plain: Bool = false, compact: Bool = false) -> some View {
        Button(action: a.perform) {
            if let image = a.systemImage { Label(a.label, systemImage: image) } else { Text(a.label) }
        }
        .buttonStyle(PopupButtonStyle(level: level, prominent: a.prominent, plain: plain, compact: compact))
        .help(a.help)
        .accessibilityLabel(a.accessibilityLabel ?? a.label)
    }
}

/// Trailing time / countdown / badge, in the theme's small type.
private struct TrailingText: View {
    let text: String
    @Environment(\.popupTheme) private var theme

    var body: some View {
        Text(text).font(theme.smallFont).foregroundStyle(theme.secondaryInk)
    }
}

/// One button look for every shape (MeetAlert SignalButtonStyle). `prominent` fills with the level's hue (exactly one
/// per popup); the rest have a soft fill and no outline (Roy), an outline only under Increase Contrast. `plain`
/// (Hairline, Thread's ×): flat text buttons, the filled one a rounded rectangle. Custom on purpose: the app is never
/// active and the panel is not key until clicked, so system `.borderedProminent` buttons would render grey.
struct PopupButtonStyle: ButtonStyle {
    var level: PopupLevel
    var prominent = false
    var plain = false
    var compact = false  // Thread bubbles: smaller type and height

    func makeBody(configuration: Configuration) -> some View {
        StyledBody(cfg: configuration, level: level, prominent: prominent, plain: plain, compact: compact)
    }

    private struct StyledBody: View {
        let cfg: Configuration
        let level: PopupLevel
        let prominent: Bool
        let plain: Bool
        let compact: Bool
        @State private var hover = false
        @Environment(\.popupTheme) private var theme
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let shape = plain ? AnyShape(RoundedRectangle(cornerRadius: theme.plainButtonRadius, style: .continuous)) : AnyShape(Capsule())
            let soft = plain ? (hover ? 0.08 : 0) : (hover ? 0.14 : 0.08)
            cfg.label
                .font(compact ? theme.compactButtonFont : plain ? (prominent ? theme.plainProminentButtonFont : theme.plainButtonFont) : theme.buttonFont)
                .lineLimit(1)
                .padding(.horizontal, compact ? 10 : plain ? (prominent ? 12 : 8) : 14)
                .frame(height: compact ? 26 : plain ? 28 : 32)
                // .destructive keeps an ink label: the critical hue on the soft fill is under 4.5:1.
                .foregroundStyle(prominent ? theme.onSignal : theme.ink)
                .background(shape.fill(prominent ? theme.signal(level) : theme.softFill.opacity(soft)))
                // No outline (Roy): soft fill only; an edge under Increase Contrast so it still reads as a button.
                .overlay(shape.stroke(contrast == .increased && !prominent ? theme.contrastStroke : .clear, lineWidth: 1.5))
                // Hover never brightens the filled button: white on a lighter fill fell to ~4.1:1.
                .opacity(prominent && hover ? 0.92 : 1)
                .scaleEffect(cfg.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: hover)
                .contentShape(shape)
                .onHover { hover = $0 }
        }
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

/// Reports the pointer entering and leaving the drawn shape; leaving 0.3 s late, so a pass across the edge doesn't
/// flicker. Only the shape counts: a compact card is laid out open, so its frame also covers the empty area below it,
/// which stays transparent and lets clicks through.
struct HoverOpen<S: Shape>: ViewModifier {
    let shape: S
    let onChange: (Bool) -> Void
    @State private var size: CGSize = .zero
    @State private var inside = false
    @State private var generation = 0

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
        generation += 1
        if now {
            onChange(true)
        } else {
            let mine = generation
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                if generation == mine { onChange(false) }
            }
        }
    }
}

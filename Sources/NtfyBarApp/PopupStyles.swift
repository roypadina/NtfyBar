import AppKit
import PadinaDesignSystem
import SwiftUI

// The popup SHAPES, drawn with the design system's surfaces, type and buttons (`pdTheme`) plus the level's own colour.
// The package's own notifications say plain words; these hold a message's markdown, links, tables and plugin blocks, so
// the shapes stay here, at their own small size. No app types: the host supplies `PopupShape`, a CaseIterable enum with
// these cases (a typealias to the style enum its config stores).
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
        var symbol: String? = nil  // may be drawn as this symbol alone in the top line
        var prominent = false    // the one filled button
        var isDismiss = false    // last, on the right; Thread's × replaces it
        var help = ""
        var accessibilityLabel: String? = nil
        var disabled = false     // "Dismiss All" skips it
        struct MenuChoice: Identifiable {
            var id: String { title }
            let title: String
            var systemImage: String? = nil
            let run: () -> Void
        }

        var menu: [MenuChoice] = []
        var menuTail: MenuChoice? = nil
        var perform: () -> Void
    }

    var id: String
    var title: String
    var titleRepeatsMeta = false  // the sender gave no title and the body speaks for itself: Thread leaves it out
    var meta: String           // source line, e.g. the topic
    var group = ""             // Thread groups cards by this (e.g. a topic id) under a `meta` header
    var trailing: String?      // a time, a countdown or a badge
    var stateWord: String?
    var stateIsRoutine = false  // nothing special: Thread leaves the word and symbol out
    var stateSymbol: String
    var level: PopupLevel
    var close: Action? = nil   // the block row's ✕ and "Dismiss All": its own dismiss (nil: none)
    var actions: [Action]
    // Kept separate so the compact layouts never choose it as their primary or symbol-only button.
    var agentCopy: Action? = nil

    func withAgentCopyInMenu(_ actions: [Action]) -> [Action] {
        guard let agentCopy else { return actions }
        guard let snooze = actions.firstIndex(where: { $0.id == "ntfybar.snooze" }) else { return actions + [agentCopy] }
        var result = actions
        result[snooze].menuTail = .init(title: agentCopy.label, systemImage: agentCopy.systemImage, run: agentCopy.perform)
        return result
    }

    /// The filled button, kept in Capsule's top row.
    var primary: Action? { actions.first { $0.prominent } ?? actions.first { $0.isDismiss } }
    /// The action drawn as its symbol alone, out of the way.
    var quiet: Action? { actions.first { $0.symbol != nil } }
}

/// Several pop-ups at once, as ONE card: a header, one accordion row per `rows` card (newest first, at most `maxRows`,
/// then `more`), then every other card as Thread bubbles. Grows downward from the panel's fixed top; past `maxHeight` it
/// scrolls under the pinned header. A click on a row toggles it in place (PullPing's Digest runs the row's primary
/// instead: here the row's buttons do that). Hover never changes its size.
struct PopupBlock {
    static let maxRows = 5
    /// A closed title is cut after this many lines; an open one is whole, up to `openLines` (a ceiling for a runaway title).
    static let closedLines = 2
    static let openLines = 8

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
    var forceContrast = false  // renders of the Increase Contrast look
    /// Pointer entered or left the drawn shape (leaving is reported 0.3 s late, so passing the edge doesn't flicker).
    var onHover: (Bool) -> Void = { _ in }
    /// Thread's × (dismiss every message).
    var onClose: () -> Void = {}
    /// Set: draw the group block instead of `shape`.
    var block: PopupBlock? = nil
    /// Only the newest card's body and buttons, for a list that has its own card around them (the bell's panel).
    var bare = false
    @ViewBuilder var details: (_ index: Int, _ signal: Color) -> Details

    /// "Dismiss All": every card's `close`, the ones that can't be dismissed right now (disabled) left alone.
    static func dismissAll(_ cards: [PopupCard]) {
        for card in cards { if let close = card.close, !close.disabled { close.perform() } }
    }

    @Environment(\.pdTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    /// The closed Capsule: its usual height, more when the title needs its second line.
    @State private var capsuleHeight = PopupShape.capsule.collapsed!.height

    private var isOpen: Bool { shape.collapsed == nil || open }
    private var highContrast: Bool { forceContrast || contrast == .increased }
    private var newest: Int { cards.count - 1 }
    private var card: PopupCard { cards[newest] }

    var body: some View {
        if cards.isEmpty {
            EmptyView()
        } else if bare {
            VStack(alignment: .leading, spacing: 7) {
                details(newest, card.level.signal)
                actionRow(card, skipDismiss: true).padding(.top, 2)
            }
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
        let shape = RoundedRectangle(cornerRadius: PDRadius.notice, style: .continuous)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                PopupSourceTag()
                signalPill(card)
                Text(card.meta).font(PDType.meta).foregroundStyle(theme.secondaryInk).lineLimit(1)
                Spacer(minLength: 0)
                trailing(card)
            }
            Text(card.title).font(PDType.font(15, .bold)).foregroundStyle(theme.ink).lineLimit(PopupBlock.openLines).fixedSize(horizontal: false, vertical: true)
            details(newest, card.level.signal)
            actionRow(card).padding(.top, 3)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(width: PopupShape.width, alignment: .topLeading)
        .background(surface(shape))
        .clipShape(shape)
        .modifier(HoverOpen(shape: shape, onChange: onHover))
    }

    // MARK: Capsule

    private var capsule: some View {
        let size = CGSize(width: PopupShape.width, height: capsuleHeight)
        let visible = VisibleShape(size: isOpen ? nil : size, radius: Self.capsuleRadius)
        return VStack(alignment: .leading, spacing: 6) {
            // Top-aligned at the closed height each: a longer title grows the row downward and nothing beside it moves.
            HStack(alignment: .top, spacing: 7) {
                PopupSourceTag().frame(height: size.height)
                signalPill(card).frame(height: size.height)
                // The whole text is always laid out, so the measured size never changes; closed, its short form is drawn.
                capsuleTitle(open: true).hidden()
                    .overlay(alignment: .topLeading) { capsuleTitle(open: isOpen) }
                    .background(alignment: .top) {
                        capsuleTitle(open: false).hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { capsuleHeight = max(PopupShape.capsule.collapsed!.height, $0) }
                    }
                    .frame(minHeight: size.height)
                topButtons.frame(height: size.height)
            }
            VStack(alignment: .leading, spacing: 7) {
                details(newest, card.level.signal)
                actionRow(card, skipPrimary: true, skipQuiet: true, topPadding: 3)
            }
            .padding(.trailing, 4).padding(.bottom, 13)
            .opacity(isOpen ? 1 : 0)
            .allowsHitTesting(isOpen)
            .accessibilityHidden(!isOpen)
        }
        .padding(.leading, 16).padding(.trailing, 12)
        .frame(width: PopupShape.width, alignment: .topLeading)
        .background(alignment: .top) {
            surface(RoundedRectangle(cornerRadius: Self.capsuleRadius, style: .continuous))
                .frame(height: isOpen ? nil : size.height)
        }
        // Clip to what is drawn, then shadow that.
        .clipShape(visible)
        .shadow(color: theme.shadow, radius: 12, y: 6)
        .modifier(HoverOpen(shape: visible, onChange: onHover))
    }

    /// Topic and time on a quiet line, then the title.
    private func capsuleTitle(open: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 5) {
                topicLine(card, open: open)
                trailing(card)
            }
            Text(card.title).font(PDType.heading).foregroundStyle(theme.ink)
                .lineLimit(open ? PopupBlock.openLines : PopupBlock.closedLines).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8.5)  // centres one title line in the usual closed height
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The topic above a title: closed on one line, its middle cut when it is too long, open whole. None when the title is the topic.
    @ViewBuilder
    private func topicLine(_ c: PopupCard, open: Bool) -> some View {
        if c.meta != c.title {
            Text(c.meta).font(PDType.small).foregroundStyle(theme.secondaryInk).lineLimit(open ? PopupBlock.openLines : 1)
                .truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Half the closed pill, a little less: a full half circle draws stray ticks at its ends.
    private static var capsuleRadius: CGFloat { 23 }

    /// Capsule top row, both states: the filled button stays put when the pill opens, so the pointer never loses it;
    /// the slot beside it holds "…" (every other action) while closed, and the quiet action when open or when it is the only one.
    private var topButtons: some View {
        let primary = card.primary
        let rest = card.actions.filter { $0.id != primary?.id }
        let quiet = card.quiet.flatMap { $0.id == primary?.id ? nil : $0 }
        let showQuiet = isOpen || rest.count == 1
        return HStack(spacing: 6) {
            if let primary { actionButton(primary, level: card.level) }
            if !rest.isEmpty {
                ZStack {
                    if let quiet, let symbol = quiet.symbol {
                        Button(action: quiet.perform) { Image(systemName: symbol) }
                            .pdButton(tip: quiet.help.isEmpty ? quiet.label : quiet.help)
                            .fixedSize()
                            .accessibilityLabel(quiet.label)
                            .opacity(showQuiet ? 1 : 0)
                            .disabled(!showQuiet || quiet.disabled)
                            .accessibilityHidden(!showQuiet)
                    }
                    if quiet == nil || rest.count > 1 {
                        Menu {
                            ForEach(card.withAgentCopyInMenu(rest)) { menuItem($0) }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .menuStyle(.button)
                        .menuIndicator(.hidden)
                        .pdButton(tip: String(localized: "More actions"))
                        .fixedSize()
                        .accessibilityLabel("More Actions")
                        .opacity(isOpen ? 0 : 1)
                        .disabled(isOpen)
                        .accessibilityHidden(isOpen)
                    }
                }
            }
        }
        .fixedSize()
    }

    // MARK: Island

    /// A small tab that hangs from the menu bar, in the header's colours. The title moves to its own line when it opens.
    private var island: some View {
        let size = PopupShape.island.collapsed!
        let radius = PDRadius.island
        let top: CGFloat = attached ? 0 : radius
        let shape = UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: radius,
                                           bottomTrailingRadius: radius, topTrailingRadius: top, style: .continuous)
        let sidePad = isOpen ? 16 : 14 + (PopupShape.width - size.width) / 2
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                PopupSourceTag()
                signalPill(card)
                if isOpen {  // open, the title has its own line below
                    Text(card.meta).font(PDType.meta).foregroundStyle(theme.secondaryInk).lineLimit(1)
                } else {
                    Text(card.title).font(PDType.heading).foregroundStyle(theme.ink).lineLimit(PopupBlock.closedLines)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                trailing(card)
            }
            .frame(height: size.height)
            .padding(.horizontal, sidePad)
            VStack(alignment: .leading, spacing: 7) {
                Text(card.title).font(PDType.font(15, .bold)).foregroundStyle(theme.ink).lineLimit(PopupBlock.openLines)
                    .fixedSize(horizontal: false, vertical: true)
                details(newest, card.level.signal)
                actionRow(card).padding(.top, 3)
            }
            .padding(.horizontal, 16).padding(.top, 1).padding(.bottom, 13)
            .opacity(isOpen ? 1 : 0)
            .allowsHitTesting(isOpen)
            .accessibilityHidden(!isOpen)
        }
        .frame(width: PopupShape.width, alignment: .topLeading)
        // Nothing shows outside the drawn shape while it opens. A plain rectangle: clipped to the uneven shape, layered symbols draw white.
        .mask(alignment: .top) { Rectangle().frame(width: isOpen ? nil : size.width, height: isOpen ? nil : size.height) }
        .background(alignment: .top) {
            surface(shape, hero: true)
                .frame(width: isOpen ? nil : size.width, height: isOpen ? nil : size.height)
                .shadow(color: theme.shadow, radius: 12, y: 6)
        }
        .modifier(HoverOpen(shape: VisibleShape(size: isOpen ? nil : size, radius: radius), onChange: onHover))
    }

    // MARK: Thread

    /// One panel, with a pinned top line for a lone message and grouped bubbles for several.
    /// No scroll bar in any popup: an always-visible one takes its width from the right margin.
    private var thread: some View {
        let shape = RoundedRectangle(cornerRadius: PDRadius.notice, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            if cards.count == 1 {
                loneThread
            } else {
                // Over the bubbles' own symbols.
                let close = xButton(String(localized: "Dismiss All"), tip: String(localized: "Dismiss all"), action: onClose).padding(.trailing, 13.5)
                let groups = Self.threadGroups(cards)
                ViewThatFits(in: .vertical) {
                    threadFeed(groups, edge: 10, tag: true).padding(.top, 4).padding(.bottom, 10)
                        .overlay(alignment: .topTrailing) { close.padding(.top, 5) }
                    // Too long: its own pinned line, so no bubble's button ever scrolls under the ×.
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 7) {
                            PopupSourceTag()
                            Text("\(cards.count) messages").font(PDType.heading).foregroundStyle(theme.ink).accessibilityAddTraits(.isHeader)
                            Spacer(minLength: 0)
                            close
                        }
                        .padding(.leading, 21).frame(height: 36)
                        ScrollView { threadFeed(groups, edge: 10).padding(.bottom, 10) }.scrollIndicators(.never).defaultScrollAnchor(.top)
                    }
                }
            }
        }
        .frame(width: PopupShape.width, alignment: .topLeading)
        .frame(maxHeight: PopupShape.threadMaxHeight, alignment: .top)
        .background(surface(shape))
        .clipShape(shape)
        .modifier(HoverOpen(shape: shape, onChange: onHover))
    }

    private var loneThread: some View {
        let body = VStack(alignment: .leading, spacing: 7) {
            if !card.titleRepeatsMeta {
                Text(card.title).font(PDType.font(15, .bold)).foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            details(newest, card.level.signal)
            actionRow(card, skipDismiss: true, skipQuiet: true, topPadding: 3)
        }
        .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 14)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                PopupSourceTag()
                // Whole when it stands for the title.
                Text(card.meta).font(PDType.heading).foregroundStyle(theme.ink).lineLimit(card.titleRepeatsMeta ? nil : PopupBlock.closedLines)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                stateAndTime(card)
                HStack(spacing: 0) {
                    if let quiet = card.quiet { symbolButton(quiet) }
                    xButton(String(localized: "Dismiss"), tip: String(localized: "Dismiss"), action: onClose)
                }
            }
            .frame(minHeight: 28)
            .padding(.leading, 16).padding(.trailing, 8.5).padding(.top, 7)
            ViewThatFits(in: .vertical) {
                body
                ScrollView { body }.scrollIndicators(.never).defaultScrollAnchor(.top)
            }
        }
    }

    private func xButton(_ label: String, tip: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        iconButton("xmark", font: .system(size: 11, weight: .bold), label: label, tip: tip, disabled: disabled, action: action)
    }

    private func symbolButton(_ a: PopupCard.Action) -> some View {
        iconButton(a.symbol ?? "", font: .system(size: 12, weight: .semibold), label: a.label,
                   tip: a.help.isEmpty ? a.label : a.help, disabled: a.disabled, action: a.perform)
    }

    private func iconButton(_ symbol: String, font: Font, label: String, tip: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(font).foregroundStyle(theme.secondaryInk)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .pdTip(tip)
        .accessibilityLabel(label)
    }

    /// Topic groups of bubbles (the Thread's body; the block's lower part).
    private func threadFeed(_ groups: [ThreadGroup], edge: CGFloat, tag: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { n, group in
                VStack(alignment: .leading, spacing: 6) {
                    if n > 0 { Rectangle().fill(highContrast ? theme.ink : theme.stroke).frame(height: 1).padding(.bottom, 4) }
                    HStack(spacing: 7) {
                        if tag && n == 0 { PopupSourceTag() }
                        Image(systemName: "tray").font(PDType.meta).foregroundStyle(theme.secondaryInk)
                        Text(cards[group.indices[0]].meta).font(PDType.heading).foregroundStyle(theme.ink)
                            .lineLimit(group.indices.contains { cards[$0].titleRepeatsMeta } ? nil : PopupBlock.closedLines)
                            .fixedSize(horizontal: false, vertical: true)
                        if group.indices.count > 1 {
                            Text("· \(group.indices.count) messages").font(PDType.meta).foregroundStyle(theme.secondaryInk).fixedSize()
                        }
                    }
                    .padding(.leading, edge + 11).padding(.trailing, 44)
                    .frame(minHeight: 28)
                    .accessibilityAddTraits(.isHeader)
                    ForEach(group.indices, id: \.self) { i in bubble(i, cards[i], onHero: block != nil).padding(.horizontal, edge) }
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

    /// `onHero`: on the block's gradient a bubble is a card; on the Thread's plain panel a soft fill.
    private func bubble(_ i: Int, _ c: PopupCard, onHero: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: PDRadius.inner, style: .continuous)
        let quiet = c.quiet
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 6) {
                Group {
                    if c.titleRepeatsMeta {
                        details(i, c.level.signal)
                    } else {
                        Text(c.title).font(PDType.heading).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                stateAndTime(c).padding(.top, 2)
                if let quiet { symbolButton(quiet).padding(.vertical, -5) }  // its hit area is taller than the line
            }
            if !c.titleRepeatsMeta { details(i, c.level.signal) }
            actionRow(c, skipDismiss: true, skipQuiet: true, topPadding: 4)
        }
        .padding(.leading, 11).padding(.trailing, quiet == nil ? 11 : 3.5).padding(.vertical, 8)
        .background(shape.fill(onHero ? theme.surface : theme.soft))
        .overlay(shape.strokeBorder(highContrast ? theme.ink : theme.stroke))
        .accessibilityElement(children: .contain)
    }

    // MARK: Block

    private func blockCard(_ b: PopupBlock) -> some View {
        let shape = RoundedRectangle(cornerRadius: PDRadius.island, style: .continuous)
        let (shown, _) = PopupBlock.split(b.rows)
        let bubbles = cards.indices.filter { !b.rows.contains($0) }
        let list = VStack(alignment: .leading, spacing: 3) {
            ForEach(shown, id: \.self) { i in blockRow(i, b).padding(.horizontal, 8) }
            if let more = b.more {
                Button(more, action: b.onMore)
                    .pdButton(tip: b.moreHelp)
                    .padding(.leading, 12).padding(.top, 2)
            }
            if !bubbles.isEmpty { threadFeed(Self.threadGroups(cards, only: bubbles), edge: 8).padding(.top, 2) }
        }
        .padding(.bottom, 8)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                PopupSourceTag()
                Image(systemName: "square.stack").font(PDType.meta).foregroundStyle(theme.secondaryInk).accessibilityHidden(true)
                Text(b.header).font(PDType.heading).foregroundStyle(theme.ink).lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button("Dismiss All", action: onClose)
                    .pdButton(tip: String(localized: "Dismiss every message"))
            }
            .padding(.leading, 19).padding(.trailing, 10)  // over the rows' and bubbles' text
            .frame(height: 40)
            // The header stays put; past `maxHeight` the rows scroll under it.
            ViewThatFits(in: .vertical) {
                list
                ScrollView { list }.scrollIndicators(.never).defaultScrollAnchor(.top)
            }
        }
        .frame(width: PopupShape.width, alignment: .topLeading)
        .frame(maxHeight: b.maxHeight, alignment: .top)
        .background(surface(shape, hero: true))
        .clipShape(shape)
        .modifier(HoverOpen(shape: shape, onChange: onHover))
    }

    /// One row on its own card: chevron, symbol + state word, topic over title, time and, closed, the primary button plus "…" for the rest. Open:
    /// the body and every button. Clicking the title part toggles it.
    private func blockRow(_ i: Int, _ b: PopupBlock) -> some View {
        let c = cards[i]
        let open = b.alwaysOpen || b.open.contains(c.id)
        let shape = RoundedRectangle(cornerRadius: PDRadius.inner, style: .continuous)
        return VStack(alignment: .leading, spacing: 4) {
            // Top-aligned at the row's least height each: the time and buttons stay put as the title grows.
            HStack(alignment: .top, spacing: 8) {
                // Always expanded: a plain label (a disabled button would dim the title under 4.5:1).
                if b.alwaysOpen {
                    rowLabel(c, open: true, chevron: false)
                        .accessibilityElement(children: .combine)
                } else {
                    Button { b.onToggle(c.id) } label: { rowLabel(c, open: open, chevron: true) }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: false, vertical: true)  // else the plain button can come out a text line short
                        .accessibilityLabel([c.stateWord, c.meta == c.title ? nil : c.meta, c.title].compactMap { $0 }.joined(separator: String(localized: ", ")))
                        .accessibilityValue(open ? "Expanded" : "Collapsed")
                        .accessibilityHint(open ? "Hides the message" : "Shows the message and its buttons")
                }
                trailing(c).frame(height: 36)
                if !open { rowButtons(c).frame(height: 36) }
                if open, let quiet = c.quiet { symbolButton(quiet).frame(height: 36) }
                if let close = c.close {  // the ✕ stays in the top line, open or closed
                    xButton(String(localized: "Dismiss \(c.title)"), tip: close.help, disabled: close.disabled, action: close.perform)
                        .frame(height: 36)
                }
            }
            if open {
                VStack(alignment: .leading, spacing: 7) {
                    details(i, c.level.signal)
                    actionRow(c, skipDismiss: c.close != nil, skipQuiet: true, topPadding: 2)
                }
                .padding(.leading, b.alwaysOpen ? 0 : 19)
                .padding(.bottom, 10)
            }
        }
        .padding(.leading, 11).padding(.trailing, 5)
        .background(shape.fill(theme.surface))
        .overlay(shape.strokeBorder(highContrast ? theme.ink : theme.stroke))
        .accessibilityElement(children: .contain)
    }

    private func rowLabel(_ c: PopupCard, open: Bool, chevron: Bool) -> some View {
        HStack(alignment: .top, spacing: 7) {
            if chevron {
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(theme.secondaryInk).frame(width: 12, height: 36)
            }
            signalPill(c).frame(height: 36)
            VStack(alignment: .leading, spacing: 0) {
                topicLine(c, open: open)
                Text(c.title).font(PDType.rowTitle).foregroundStyle(theme.ink).lineLimit(open ? PopupBlock.openLines : PopupBlock.closedLines)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    /// A closed row's buttons: its primary (unfilled: one row is not the whole card) and "…" with the rest; Dismiss is the ✕.
    private func rowButtons(_ c: PopupCard) -> some View {
        let actions = c.actions.filter { !$0.isDismiss }
        let primaryID = (actions.first { $0.prominent } ?? actions.first)?.id
        let withMenu = c.withAgentCopyInMenu(actions)
        var primary = withMenu.first { $0.id == primaryID }
        primary?.prominent = false
        let rest = withMenu.filter { $0.id != primaryID }
        return HStack(spacing: 6) {
            if let primary { actionButton(primary, level: c.level) }
            if !rest.isEmpty {
                Menu {
                    ForEach(rest) { menuItem($0) }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .pdButton(tip: String(localized: "More actions"))
                .fixedSize()
                .accessibilityLabel("More Actions")
            }
        }
        .fixedSize()
    }

    // MARK: Shared

    /// The priority; a popup without one (a plugin's, the flood notice) has its symbol alone.
    private func signalPill(_ c: PopupCard) -> some View { SignalPill(symbol: c.stateSymbol, word: c.stateWord, level: c.level) }

    @ViewBuilder
    private func trailing(_ c: PopupCard) -> some View {
        if let text = c.trailing { Text(text).font(PDType.small).foregroundStyle(theme.secondaryInk).fixedSize() }
    }

    private func stateAndTime(_ c: PopupCard) -> some View {
        HStack(spacing: 5) {
            if let word = c.stateWord, !c.stateIsRoutine {
                Text(Image(systemName: c.stateSymbol)).foregroundStyle(c.level.signal).accessibilityHidden(true)
                Text(word).foregroundStyle(theme.ink)
            }
            trailing(c)
        }
        .font(PDType.small)
        .fixedSize()
    }

    /// A plain card or the header's gradient (`hero`), with a soft edge: 2 pt of ink under Increase Contrast.
    private func surface<S: InsettableShape>(_ shape: S, hero: Bool = false) -> some View {
        shape.fill(hero ? AnyShapeStyle(theme.hero) : AnyShapeStyle(theme.surface))
            .overlay(shape.strokeBorder(highContrast ? theme.ink : theme.stroke, lineWidth: highContrast ? 2 : 1))
    }

    /// The full button row: the filled button first, the rest folding into "More" as the width requires, dismiss on the
    /// right. Skip the buttons already drawn in the top line.
    @ViewBuilder
    private func actionRow(_ c: PopupCard, skipPrimary: Bool = false, skipDismiss: Bool = false, skipQuiet: Bool = false,
                           topPadding: CGFloat = 0) -> some View {
        let primary = skipPrimary ? c.primary : nil
        let quiet = skipQuiet ? c.quiet : nil
        let all = c.actions.filter { $0.id != primary?.id && $0.id != quiet?.id && !(skipDismiss && $0.isDismiss) }
        if !all.isEmpty || c.agentCopy != nil {
            actionRows(c, all: all).padding(.top, topPadding)
        }
    }

    private func actionRows(_ card: PopupCard, all: [PopupCard.Action]) -> some View {
        let level = card.level
        let dismiss = all.first { $0.isDismiss }
        let others = all.filter { !$0.isDismiss }
        let first = others.filter(\.prominent)
        let rest = others.filter { !$0.prominent }
        func row(_ shown: [PopupCard.Action], _ overflow: [PopupCard.Action]) -> some View {
            HStack(spacing: PDSpace.gap) {
                ForEach(shown) { a in actionButton(a, level: level).fixedSize() }
                if !overflow.isEmpty {
                    Menu("More") {
                        ForEach(overflow) { menuItem($0) }
                    }
                    .menuStyle(.button)
                    .pdButton(tip: String(localized: "More actions"))
                    .fixedSize()
                }
                Spacer(minLength: 0)
                if let dismiss { actionButton(dismiss, level: level).fixedSize() }
            }
        }
        let fallback = card.withAgentCopyInMenu(rest)
        let hasSnooze = rest.contains { $0.id == "ntfybar.snooze" }
        return ViewThatFits(in: .horizontal) {
            if let agentCopy = card.agentCopy { row(first + rest + [agentCopy], []) }
            if hasSnooze || card.agentCopy == nil {
                row(first + fallback, [])
            } else if let agentCopy = card.agentCopy {
                row(first + rest, [agentCopy])
            }
            row(first + fallback.prefix(1), Array(fallback.dropFirst(1)))
            row(first, fallback)
            row([], card.withAgentCopyInMenu(others))
        }
    }

    @ViewBuilder
    private func menuItem(_ a: PopupCard.Action) -> some View {
        if a.menu.isEmpty {
            if a.id == "ntfybar.agent-copy", let image = a.systemImage {
                Button(action: a.perform) { Label(a.label, systemImage: image) }
            } else {
                Button(a.label, action: a.perform)
            }
        } else {
            Menu(a.label) { menuChoices(a) }
        }
    }

    @ViewBuilder
    private func actionButton(_ a: PopupCard.Action, level: PopupLevel) -> some View {
        if a.menu.isEmpty {
            plainActionButton(a, level: level)
        } else {
            Menu(a.label) { menuChoices(a) }
                .menuStyle(.button)
                .pdButton(tip: a.help)
        }
    }

    @ViewBuilder
    private func menuChoices(_ a: PopupCard.Action) -> some View {
        ForEach(a.menu) { Button($0.title, action: $0.run) }
        if let tail = a.menuTail {
            Divider()
            Button(action: tail.run) {
                if let image = tail.systemImage { Label(tail.title, systemImage: image) }
                else { Text(tail.title) }
            }
        }
    }

    private func plainActionButton(_ a: PopupCard.Action, level: PopupLevel) -> some View {
        let button = Button(action: a.perform) {
            if a.id == "ntfybar.agent-copy", let image = a.systemImage {
                ZStack {
                    Label(AgentCopyNotice.label, systemImage: "doc.on.doc").hidden().accessibilityHidden(true)
                    Label(a.label, systemImage: image)
                }
            } else if let image = a.systemImage {
                Label(a.label, systemImage: image)
            } else {
                Text(a.label)
            }
        }
        return Group {
            if a.prominent { button.buttonStyle(SignalButtonStyle(level: level)).pdTip(a.help) } else { button.pdButton(tip: a.help) }
        }
        .accessibilityLabel(a.accessibilityLabel ?? a.label)
    }
}

/// A level's symbol and word on its own colour.
struct SignalPill: View {
    let symbol: String
    var word: String?
    let level: PopupLevel

    var body: some View {
        HStack(spacing: 4) {
            Text(Image(systemName: symbol)).font(.system(size: 10, weight: .bold)).accessibilityHidden(word != nil)
            if let word { Text(word).font(PDType.pill.weight(.bold)) }
        }
        .foregroundStyle(PopupLevel.onSignal)
        .padding(.horizontal, word == nil ? 6 : 8)
        .frame(height: 19)
        .background(Capsule().fill(level.signal))
        .fixedSize()
    }
}

/// The one filled button of a popup, in its level's colour and the shape of the design system's buttons. Those have only the accent.
struct SignalButtonStyle: ButtonStyle {
    let level: PopupLevel

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(PDType.button).lineLimit(1)
            .padding(.horizontal, PDSpace.inner).frame(height: 26)
            .foregroundStyle(PopupLevel.onSignal)
            .background(Capsule().fill(level.signal))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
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

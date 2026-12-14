import AppKit
import NtfyBarCore
import SwiftUI
import XCTest
@testable import NtfyBarApp

/// Popup styles: stack layout, the reserved height, the fixed style, colour contrast and no panel shortcuts.
/// Pure functions and views only: no panel is shown, no config or network is touched.
@MainActor
final class PopupStyleTests: XCTestCase {
    private let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)

    private func states(_ us: [PopupUrgency], style: AlertStyle? = nil) -> [PopupState] {
        us.enumerated().map { n, u in
            var c = PopupFixtures.content(u)
            c.key = "k\(n)"
            return PopupState(c, style: style ?? u.defaultStyle)
        }
    }

    private func height(_ feed: PopupFeed) -> CGFloat {
        NSHostingView(rootView: PopupView(feed: feed, perform: { _, _ in }, relayout: {})).fittingSize.height
    }

    /// One message keeps its own style; only Thread messages stay a Thread; anything more is one block.
    func test_mode() {
        XCTAssertEqual(PopupFeed(states([.high])).mode, .single(.hairline), "a single item still uses the single panel")
        XCTAssertEqual(PopupFeed(states([.low], style: .capsule)).mode, .single(.capsule))
        XCTAssertEqual(PopupFeed(states([.low, .normal])).mode, .thread)
        XCTAssertEqual(PopupFeed(states([.high, .urgent])).mode, .block)
        XCTAssertEqual(PopupFeed(states([.low, .high])).mode, .block, "a card and the Thread: one block")
        let feed = PopupFeed(states([.high, .urgent]))
        feed.remove(feed.items[0])
        XCTAssertEqual(feed.mode, .single(.hairline), "back to the remaining message's own style")
        XCTAssertEqual(feed.style, .hairline)
        XCTAssertEqual(PopupFeed(states([.high, .urgent])).style, .thread, "a block is a full card: no inset")
    }

    /// At most five rows, newest first; the rest go to "+N more", which counts the urgent ones.
    func test_blockRowsCapAndOverflow() {
        let split = PopupBlock.split(Array(0..<7))
        XCTAssertEqual(split.shown, [6, 5, 4, 3, 2])
        XCTAssertEqual(split.hidden, [1, 0])
        let feed = PopupFeed(states([.urgent, .high, .high, .high, .high, .high, .high]))
        let block = PopupView.block(feed)
        XCTAssertEqual(block.header, "7 messages · 1 urgent")
        XCTAssertEqual(block.more, "+2 more · 1 urgent")
        XCTAssertNil(PopupView.block(PopupFeed(states([.high, .high]))).more)
        let mixed = PopupView.block(PopupFeed(states([.low, .high, .normal])))
        XCTAssertEqual(mixed.rows, [1], "Thread messages are bubbles, not rows")
        XCTAssertEqual(mixed.header, "3 messages")
    }

    /// Accordion: a click opens one row and closes the other click-opened ones; rows opened for the user close only by
    /// their own click; a click on an open row closes it.
    func test_accordion() {
        var (clicked, auto) = PopupBlock.toggled("a", clicked: [], auto: ["u"])
        XCTAssertEqual(clicked, ["a"]); XCTAssertEqual(auto, ["u"])
        (clicked, auto) = PopupBlock.toggled("b", clicked: clicked, auto: auto)
        XCTAssertEqual(clicked, ["b"], "opening b closes a"); XCTAssertEqual(auto, ["u"], "the urgent row stays open")
        (clicked, auto) = PopupBlock.toggled("u", clicked: clicked, auto: auto)
        XCTAssertEqual(auto, [], "an urgent row closes by its own click"); XCTAssertEqual(clicked, ["b"])
        (clicked, auto) = PopupBlock.toggled("b", clicked: clicked, auto: auto)
        XCTAssertEqual(clicked, [])
        // Expand and collapse change the drawn height.
        let feed = PopupFeed(states([.high, .high]))
        let closed = height(feed)
        feed.toggle("k0")
        XCTAssertGreaterThan(height(feed), closed + 30)
        feed.toggle("k0")
        XCTAssertEqual(height(feed), closed, accuracy: 0.5)
    }

    /// Urgent rows start open; the only row starts open; at two rows only urgent ones stay open; Always expanded opens all.
    func test_urgentStartsExpanded() {
        let feed = PopupFeed(states([.high, .urgent, .high]))
        XCTAssertEqual(feed.auto, ["k1"])
        XCTAssertEqual(PopupView.block(feed).open, ["k1"])
        let withThread = PopupFeed(states([.low, .high]))
        XCTAssertEqual(withThread.auto, ["k1"], "the only row next to the Thread starts open")
        let left = PopupFeed(states([.low, .high, .high]))
        XCTAssertEqual(left.auto, [])
        left.remove(left.items[2])
        XCTAssertEqual(left.auto, ["k1"], "the row left alone next to the Thread opens")
        feed.items[0].failed = "copy"
        XCTAssertTrue(PopupView.block(feed).open.contains("k0"), "a failed row opens")
        let all = PopupFeed(states([.high, .high, .high]))
        let collapsed = height(all)
        all.alwaysExpanded = true
        XCTAssertTrue(PopupView.block(all).alwaysOpen)
        XCTAssertGreaterThan(height(all), collapsed + 60)
    }

    /// The block hangs from its top and never leaves the visible frame: a tall one is capped (it scrolls inside).
    func test_blockFitsVisibleFrame() {
        let f = PopupPanel.frame(column: .topRight, style: .thread, cardHeight: 5000, top: visible.maxY - 12, visible: visible)
        XCTAssertTrue(visible.contains(f))
        XCTAssertEqual(f.maxY, visible.maxY - 12)
        XCTAssertEqual(f.maxX, visible.maxX - 12)
        let feed = PopupFeed(states(Array(repeating: .urgent, count: 7)))
        feed.maxHeight = 400
        XCTAssertLessThanOrEqual(height(feed), 401, "the view caps itself and scrolls")
        // Growing changes only the height: same top, same x.
        let small = PopupPanel.frame(column: .topCenter, style: .thread, cardHeight: 200, top: 860, visible: visible)
        let big = PopupPanel.frame(column: .topCenter, style: .thread, cardHeight: 400, top: 860, visible: visible)
        XCTAssertEqual(small.maxY, big.maxY); XCTAssertEqual(small.minX, big.minX)
        let capsule = PopupPanel.frame(column: .topRight, style: .capsule, cardHeight: 150, top: 860, visible: visible)
        XCTAssertEqual(capsule.maxX - AlertStyle.capsule.inset, visible.maxX - 12, "the visible card sits 12 pt in")
        XCTAssertEqual(capsule.width, AlertStyle.width + 56)
    }

    /// The real panel's path: one hosting view, live, while messages join and leave. The block grows and shrinks, and
    /// the view survives the feed changing under it.
    func test_liveHostGrowsAndShrinks() {
        let feed = PopupFeed(states([.high]))
        let host = NSHostingView(rootView: PopupView(feed: feed, perform: { _, _ in }, relayout: {}))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 600), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host  // never ordered front
        func h() -> CGFloat {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        let one = h()
        var c = PopupFixtures.content(.urgent)
        c.key = "k9"
        feed.add(PopupState(c))
        let two = h()
        XCTAssertGreaterThan(two, one, "the second message turns it into a block")
        XCTAssertEqual(feed.mode, .block)
        feed.remove(feed.items[1])
        XCTAssertEqual(h(), one, accuracy: 0.5, "back to the single card")
    }

    /// × on a group runs every Dismiss as a bulk close (the Ko-fi card skips that moment); a lone Dismiss is not bulk.
    func test_closeAllIsBulk() {
        var seen: [Bool] = []
        let feed = PopupFeed(states([.high, .urgent, .normal]))
        PopupView(feed: feed, perform: { _, _ in seen.append(PopupPanel.bulkClose) }, relayout: {}).closeAll()
        XCTAssertEqual(seen, [true, true, true])
        XCTAssertFalse(PopupPanel.bulkClose)
        seen = []
        PopupView(feed: PopupFeed(states([.low])), perform: { _, _ in seen.append(PopupPanel.bulkClose) }, relayout: {}).closeAll()
        XCTAssertEqual(seen, [false], "a lone Thread bubble's × is a normal Dismiss")
    }

    /// Clearing a group one ✕ at a time is triage too: every row's Dismiss, the last one included, is a bulk close.
    func test_rowCloseOneByOneIsBulk() {
        var seen: [Bool] = []
        let feed = PopupFeed(states([.high, .urgent, .normal]))
        let view = PopupView(feed: feed, perform: { _, s in seen.append(PopupPanel.bulkClose); feed.remove(s) }, relayout: {})
        let rows = feed.items
        view.card(rows[0]).close?.perform()
        view.card(rows[1]).close?.perform()
        XCTAssertEqual(feed.items.count, 1)
        view.card(rows[2]).actions.first { $0.isDismiss }?.perform()  // the last one, left as a lone card with a Dismiss button
        XCTAssertEqual(seen, [true, true, true])
        XCTAssertFalse(PopupPanel.bulkClose)
    }

    /// Hover never changes a block's size, and a lone compact popup is laid out open, so hover reveals inside a fixed frame.
    func test_hoverChangesNoSize() {
        let feed = PopupFeed(states([.high, .urgent, .normal]))
        let before = height(feed)
        feed.hovering = true
        XCTAssertEqual(height(feed), before)
        let capsule = PopupFeed(states([.high], style: .capsule))
        let closed = height(capsule)
        capsule.hovering = true
        XCTAssertEqual(height(capsule), closed)
    }

    /// One Thread panel, grouped by topic, newest first all the way through: groups by their newest message, then inside.
    func test_threadGroups() {
        func card(_ group: String) -> PopupCard {
            PopupCard(id: UUID().uuidString, title: "", meta: group, group: group, stateSymbol: "bell", level: .info, actions: [])
        }
        let groups = PopupCardView<EmptyView>.threadGroups(["a", "b", "a", "c", "b"].map(card))
        XCTAssertEqual(groups.map(\.id), ["b", "c", "a"])
        XCTAssertEqual(groups.map(\.indices), [[4, 1], [3], [2, 0]])
    }

    /// "Dismiss All" runs every card's close except a disabled one; each block row has its own ✕ for the last one.
    func test_dismissAllRunsEveryEnabledClose() {
        var closed: [String] = []
        func card(_ id: String, disabled: Bool = false) -> PopupCard {
            PopupCard(id: id, title: id, meta: "", stateSymbol: "bell", level: .info,
                      close: PopupCard.Action(id: "close", label: "Dismiss", disabled: disabled, perform: { closed.append(id) }),
                      actions: [])
        }
        PopupCardView<EmptyView>.dismissAll([card("a"), card("b", disabled: true), card("c"), PopupCard(id: "d", title: "d", meta: "", stateSymbol: "bell", level: .info, actions: [])])
        XCTAssertEqual(closed, ["a", "c"])
    }

    /// A message that stays keeps the whole Thread; otherwise the longest timeout wins.
    func test_threadTimeout() {
        XCTAssertEqual(PopupPanel.timeout([20]), 20)
        XCTAssertEqual(PopupPanel.timeout([0, 20]), 0)
        XCTAssertEqual(PopupPanel.timeout([20, 60, 5]), 60)
    }

    /// Thread grows with its feed up to `threadMaxHeight`, then scrolls.
    func test_threadHeight() {
        func height(_ n: Int) -> CGFloat {
            let all = PopupFixtures.thread()
            let feed = PopupFeed((0..<n).map { i in
                var c = all[i % all.count]
                c.key = "k\(i)"
                return PopupState(c, style: .thread)
            })
            return NSHostingView(rootView: PopupView(feed: feed, perform: { _, _ in }, relayout: {})).fittingSize.height
        }
        XCTAssertGreaterThan(height(3), height(1) + 100)
        XCTAssertLessThanOrEqual(height(3), AlertStyle.threadMaxHeight)
        XCTAssertEqual(height(20), AlertStyle.threadMaxHeight, accuracy: 1)
    }

    func test_styleIsFixedForThePopup() {
        let state = PopupState(PopupFixtures.content(.low), style: .island)
        state.content = PopupFixtures.content(.urgent)
        XCTAssertEqual(state.style, .island)
        XCTAssertEqual(PopupState(PopupFixtures.content(.urgent)).style, .hairline, "no style given: the case's default")
        XCTAssertEqual(PopupState(PopupFixtures.content(.high)).style, .hairline)
        XCTAssertEqual(PopupState(PopupFixtures.content(.normal)).style, .thread)
    }

    /// The compact styles are always laid out open, so the measured height is the open height (no clipping on hover).
    func test_compactHeightIsTheOpenHeight() {
        for style in [AlertStyle.capsule, .island] {
            for u in PopupUrgency.allCases {
                func height(_ open: Bool) -> CGFloat {
                    let host = NSHostingView(rootView: PopupView(state: PopupState(PopupFixtures.content(u), style: style),
                                                                 forceOpen: open))
                    return host.fittingSize.height
                }
                XCTAssertEqual(height(false), height(true), "\(style) \(u)")
            }
        }
    }

    /// Hover counts only over the drawn shape: a closed popup's empty area (where the next popup sits) is outside.
    func test_hoverRegionIsTheDrawnShape() {
        let card = CGRect(x: 0, y: 0, width: AlertStyle.width, height: 220)
        let island = VisibleShape(size: AlertStyle.island.collapsed, radius: 20).path(in: card)
        XCTAssertTrue(island.contains(CGPoint(x: card.midX, y: 20)))
        XCTAssertFalse(island.contains(CGPoint(x: card.midX, y: 60)), "below the closed Island")
        XCTAssertFalse(island.contains(CGPoint(x: 20, y: 20)), "beside the 420-wide Island")
        let capsule = VisibleShape(size: AlertStyle.capsule.collapsed, radius: 24).path(in: card)
        XCTAssertTrue(capsule.contains(CGPoint(x: 100, y: 24)))
        XCTAssertFalse(capsule.contains(CGPoint(x: 100, y: 80)), "below the closed Capsule")
        XCTAssertTrue(VisibleShape(size: nil, radius: 24).path(in: card).contains(CGPoint(x: 100, y: 200)), "open: the whole card")
    }

    private var appSources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/NtfyBarApp")
    }

    func test_noPanelShortcuts() throws {
        for file in ["PopupPanel.swift", "PopupStyles.swift"] {
            let text = try String(contentsOf: appSources.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(text.contains(".keyboardShortcut("), "\(file) has a keyboard shortcut")
        }
    }

    /// The kit files stay app-neutral (copyable into a shared kit), and shapes take every colour and font from the theme.
    func test_kitIsAppNeutral() throws {
        for file in ["PopupTheme.swift", "PopupStyles.swift"] {
            let text = try String(contentsOf: appSources.appendingPathComponent(file), encoding: .utf8)
            for app in ["NtfyBarCore", "PopupContent", "PopupState", "PopupFeed", "AlertStyle", "PopupUrgency"] {
                XCTAssertFalse(text.contains(app), "\(file) uses the app's \(app)")
            }
            XCTAssertNil(text.range(of: #"(?<!Popup)Theme\."#, options: .regularExpression), "\(file) uses the app's Theme")
        }
        let shapes = try String(contentsOf: appSources.appendingPathComponent("PopupStyles.swift"), encoding: .utf8)
        // A literal colour or font: `Color(…)`, `.black`, `(.primary)`, `.system(size:…)`, `Font.…`, `NSColor`.
        for pattern in [#"Color\("#, #"(?<![\w.])\.(black|white|primary|secondary|red|gray)\b"#, #"\.system\("#, #"\bFont\."#, "NSColor"] {
            XCTAssertNil(shapes.range(of: pattern, options: .regularExpression), "PopupStyles.swift hard-codes \(pattern); use a PopupTheme token")
        }
    }

    // MARK: contrast (WCAG 2): every text token of every theme, on every surface it sits on

    private func rgba(_ color: Color, _ appearance: NSAppearance.Name) -> (Double, Double, Double, Double) {
        var out = (0.0, 0.0, 0.0, 0.0)
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            let c = NSColor(color).usingColorSpace(.sRGB)!
            out = (c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent)
        }
        return out
    }

    /// `color` composited over an opaque `background`.
    private func rgb(_ color: Color, over background: (Double, Double, Double), _ appearance: NSAppearance.Name) -> (Double, Double, Double) {
        let c = rgba(color, appearance)
        return (c.0 * c.3 + background.0 * (1 - c.3), c.1 * c.3 + background.1 * (1 - c.3), c.2 * c.3 + background.2 * (1 - c.3))
    }

    private func hex(_ h: UInt32) -> (Double, Double, Double) {
        (Double(h >> 16 & 0xFF) / 255, Double(h >> 8 & 0xFF) / 255, Double(h & 0xFF) / 255)
    }

    private func ratio(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
        func lum(_ c: (Double, Double, Double)) -> Double {
            func f(_ x: Double) -> Double { x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(c.0) + 0.7152 * f(c.1) + 0.0722 * f(c.2)
        }
        let (x, y) = (lum(a), lum(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// Light glass is measured on the opaque surface (#ECECEC, darker than white-tinted glass), dark glass on the ink
    /// (#0D1221) and on the opaque surface; Island on its own fill, always dark.
    func test_contrast() {
        for theme in PopupTheme.all {
            let hues = PopupLevel.allCases.map { ($0.rawValue, theme.signal($0)) }
            for appearance in [NSAppearance.Name.aqua, .accessibilityHighContrastAqua, .darkAqua, .accessibilityHighContrastDarkAqua] {
                let dark = appearance == .darkAqua || appearance == .accessibilityHighContrastDarkAqua
                let opaque = rgb(theme.opaqueSurface, over: hex(0x000000), appearance)
                let surfaces = dark ? [("opaque", opaque), ("ink", hex(0x0D1221))] : [("opaque", opaque)]
                for (where_, bg) in surfaces {
                    let bubble = rgb(theme.softFill.opacity(0.06), over: bg, appearance)
                    for (name, text) in [("ink", theme.ink), ("secondaryInk", theme.secondaryInk), ("link", theme.link)] + hues {
                        for (on, b) in [(where_, bg), ("bubble on \(where_)", bubble)] {
                            XCTAssertGreaterThanOrEqual(ratio(rgb(text, over: b, appearance), b), 4.5,
                                                        "\(theme.name) \(name) on \(on), \(appearance.rawValue)")
                        }
                    }
                }
                for (name, hue) in hues {
                    let fill = rgb(hue, over: opaque, appearance)
                    XCTAssertGreaterThanOrEqual(ratio(rgb(theme.onSignal, over: fill, appearance), fill), 4.5,
                                                "\(theme.name) onSignal on \(name), \(appearance.rawValue)")
                }
            }
            // Island: always dark.
            for appearance in [NSAppearance.Name.darkAqua, .accessibilityHighContrastDarkAqua] {
                let fill = rgb(theme.islandFill, over: hex(0x000000), appearance)
                for (name, text) in [("islandInk", theme.islandInk), ("secondaryInk", theme.secondaryInk), ("link", theme.link)] + hues {
                    XCTAssertGreaterThanOrEqual(ratio(rgb(text, over: fill, appearance), fill), 4.5,
                                                "\(theme.name) \(name) on Island, \(appearance.rawValue)")
                }
                for (name, hue) in hues {
                    let f = rgb(hue, over: fill, appearance)
                    XCTAssertGreaterThanOrEqual(ratio(rgb(theme.onSignal, over: f, appearance), f), 4.5,
                                                "\(theme.name) onSignal on \(name) in Island, \(appearance.rawValue)")
                }
            }
        }
    }
}

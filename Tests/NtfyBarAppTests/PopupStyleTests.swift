import AppKit
import NtfyBarCore
import PadinaDesignSystem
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
        XCTAssertGreaterThan(height(feed), closed + 20)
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

    func test_copyIsTheQuietAction() {
        let state = PopupState(PopupFixtures.content(.urgent))
        let view = PopupView(state: state)
        let card = view.card(state)
        XCTAssertEqual(card.quiet?.id, "copy")
        XCTAssertEqual(card.actions.compactMap(\.symbol), ["doc.on.doc"])
        state.flashed = "copy"
        XCTAssertEqual(view.card(state).quiet?.symbol, "checkmark")
        state.flashed = nil
        state.failed = "copy"
        XCTAssertEqual(view.card(state).quiet?.symbol, "exclamationmark.triangle")
    }

    /// A message without a title is not headed by its topic twice; a title of its own always shows.
    func test_titleRepeatsMeta() {
        func repeats(_ title: String, body: String = "All files were copied.") -> Bool {
            let state = PopupState(PopupFixtures.message("Backups", title: title, body: body, priority: 2))
            return PopupView(state: state).card(state).titleRepeatsMeta
        }
        XCTAssertTrue(repeats(""))
        XCTAssertFalse(repeats("Backup finished"))
        XCTAssertFalse(repeats("", body: ""), "nothing else to show")
    }

    /// Closed or open, the topic takes one line above the title: a group row keeps its height, the closed Capsule too.
    func test_topicCostsNoHeight() {
        func rows(_ label: String) -> CGFloat {
            height(PopupFeed((0..<2).map { i in
                var c = PopupFixtures.message(label, title: "Pump stopped", body: "Restart it.", priority: 4)
                c.key = "k\(i)"
                return PopupState(c)
            }))
        }
        XCTAssertEqual(rows("Garden"), rows("Pump stopped"), accuracy: 0.5, "a title equal to the topic draws no topic line")
        XCTAssertEqual(rows(String(repeating: "Garden sensors ", count: 12)), rows("Garden"), accuracy: 0.5, "a long topic is cut in the middle")
    }

    /// Only the default priority goes without its word in the Thread.
    func test_routineState() {
        for p in 1...5 {
            let state = PopupState(PopupFixtures.message("Backups", title: "Backup finished", body: "", priority: p))
            XCTAssertEqual(PopupView(state: state).card(state).stateIsRoutine, p == 3)
        }
    }

    /// A plugin's button named "copy" keeps its words: a Copy symbol would hide what it does.
    func test_pluginCopyKeepsItsLabel() {
        var c = PopupFixtures.content(.low)
        c.buttons = [PopupContent.Button(id: "copy", label: "Restart service", action: .plugin("copy"))]
        let state = PopupState(c)
        XCTAssertNil(PopupView(state: state).card(state).quiet)
    }

    /// Everything past the eighth line has a "Show more": hard breaks of either kind, and wrapped lines.
    func test_isLong() {
        XCTAssertFalse(PopupView.isLong(Array(repeating: "ok", count: 8).joined(separator: "\n")))
        XCTAssertTrue(PopupView.isLong(Array(repeating: "ok", count: 9).joined(separator: "\n")))
        XCTAssertTrue(PopupView.isLong(Array(repeating: "ok", count: 9).joined(separator: "\r\n")))
        let wraps = String(repeating: "wide words here ", count: 6)
        XCTAssertTrue(PopupView.isLong(Array(repeating: wraps, count: 5).joined(separator: "\n")), "five lines that wrap to ten")
    }

    func test_loneThreadOmitsTheQuietActionRow() {
        let quiet = PopupFixtures.message("Backups", title: "Backup finished", body: "All files were copied.", priority: 2)
        let action = NtfyAction(action: "view", label: "Open report", url: "https://example.com/report")
        let withAction = PopupFixtures.message("Backups", title: "Backup finished", body: "All files were copied.", priority: 2, actions: [action])
        XCTAssertGreaterThanOrEqual(height(PopupFeed([PopupState(withAction)])) - height(PopupFeed([PopupState(quiet)])), 26)
    }

    func test_loneThreadCapsAnExpandedMessage() {
        let text = String(repeating: "All files were copied.\n", count: 100)
        let state = PopupState(PopupFixtures.message("Backups", title: "Backup finished", body: text, priority: 2))
        state.expanded = true
        XCTAssertLessThanOrEqual(height(PopupFeed([state])), AlertStyle.threadMaxHeight)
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

    /// The shapes know no app types, and take every colour from the design system or the level.
    func test_shapesAreAppNeutral() throws {
        let shapes = try String(contentsOf: appSources.appendingPathComponent("PopupStyles.swift"), encoding: .utf8)
        for app in ["NtfyBarCore", "PopupContent", "PopupState", "PopupFeed", "AlertStyle", "PopupUrgency"] {
            XCTAssertFalse(shapes.contains(app), "PopupStyles.swift uses the app's \(app)")
        }
        for pattern in [#"Color\("#, #"(?<![\w.])\.(black|white|primary|secondary|red|gray)\b"#, "NSColor"] {
            XCTAssertNil(shapes.range(of: pattern, options: .regularExpression), "PopupStyles.swift hard-codes \(pattern); use pdTheme or the level's signal")
        }
    }

    // MARK: colours (the package tests its own; these are this app's: the accent and the priorities)

    func test_accentIsReadable() { XCTAssertEqual(Theme.look.contrastProblems(), []) }

    /// Words on a priority's fill, and a bubble's priority symbol on the bubble, in every appearance.
    func test_priorityContrast() {
        for look in PDContrast.appearances {
            for level in PopupLevel.allCases {
                XCTAssertGreaterThanOrEqual(PDContrast.ratio(PopupLevel.onSignal, level.signal, look), 4.5, "words on \(level), \(look.rawValue)")
                for (name, behind) in [("soft", Theme.look.soft), ("surface", Theme.look.surface)] {
                    XCTAssertGreaterThanOrEqual(PDContrast.ratio(level.signal, behind, look), 3, "\(level) symbol on \(name), \(look.rawValue)")
                }
            }
        }
    }

    /// Popups stay about the size they were before the design system (520 wide; Hairline 129, open Capsule 150, open Island 140 high).
    func test_popupsStaySmall() {
        XCTAssertEqual(AlertStyle.capsule.collapsed, CGSize(width: 520, height: 48))
        XCTAssertEqual(AlertStyle.island.collapsed, CGSize(width: 420, height: 40))
        for (style, most) in [(AlertStyle.hairline, 129.0), (.capsule, 150), (.island, 140)] {
            XCTAssertLessThanOrEqual(height(PopupFeed(states([.high], style: style))) - style.inset, most, "\(style)")
        }
    }
}

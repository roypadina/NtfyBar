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

    private func item(_ style: AlertStyle, _ position: PopupSettings.Position = .topCenter, height: CGFloat = 150) -> PopupPanel.StackItem {
        PopupPanel.StackItem(position: position, style: style, visualHeight: style.collapsed?.height ?? height, cardHeight: height)
    }

    func test_stackOffsets() {
        XCTAssertEqual(PopupPanel.stackOffsets([152, 152, 152, 152], gap: 10, room: 520), [0, 162, 324, nil])
        XCTAssertEqual(PopupPanel.stackOffsets([152, 152], gap: 10, room: 100), [0, nil], "the first always shows")
        XCTAssertEqual(PopupPanel.stackOffsets([152, 400, 40], gap: 10, room: 520), [0, nil, nil], "order kept: no skipping ahead")
        XCTAssertEqual(PopupPanel.stackOffsets([48, 48], fit: [48, 500], gap: 10, room: 520), [0, nil], "room for the open card")
    }

    func test_stackFrames_columnsAndInset() {
        let items = [item(.hairline), item(.capsule, .topRight), item(.capsule), item(.hairline, .topRight)]
        let f = PopupPanel.stackFrames(items, visible: visible, menuBarBottom: 875).map(\.frame)
        XCTAssertEqual(f[0].maxY, visible.maxY - 12)  // Hairline, top centre
        XCTAssertEqual(f[1].maxY, visible.maxY - 12)  // first of the right column
        XCTAssertEqual(f[2].maxY, visible.maxY - 12 - 150 - 10)  // below the Hairline
        XCTAssertEqual(f[3].maxY, visible.maxY - 12 - 48 - 10)   // below the closed Capsule
        XCTAssertEqual(f[1].maxX - AlertStyle.capsule.inset, visible.maxX - 12)  // the visible card sits 12 pt in
        XCTAssertEqual(f[3].maxX, visible.maxX - 12)
        XCTAssertEqual(f[2].midX, visible.midX)
        XCTAssertEqual(f[2].width, AlertStyle.width + 56)
    }

    /// Every open/closed combination of a mixed stack: the drawn cards never overlap and stay inside the visible frame,
    /// and opening a popup never moves it or anything above it.
    func test_stackNeverCoversWhenAPopupOpens() {
        let styles: [AlertStyle] = [.island, .capsule, .hairline, .capsule, .island, .thread]
        let open: [CGFloat] = [180, 160, 150, 220, 200, 420]
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        for position in PopupSettings.Position.allCases {
            for mask in 0..<(1 << styles.count) {
                let items = styles.indices.map { i in
                    PopupPanel.StackItem(position: position, style: styles[i],
                                         visualHeight: mask & (1 << i) != 0 || styles[i].collapsed == nil ? open[i] : styles[i].collapsed!.height,
                                         cardHeight: open[i])
                }
                let layout = PopupPanel.stackFrames(items, visible: screen, menuBarBottom: screen.maxY)
                let drawn = zip(items, layout).filter { $0.1.shown }.map { item, l in
                    CGRect(x: l.frame.minX + item.style.inset, y: l.frame.maxY - item.visualHeight, width: AlertStyle.width, height: item.visualHeight)
                }
                for (a, r) in drawn.enumerated() {
                    XCTAssertTrue(screen.contains(r), "mask \(mask): card \(a) leaves the screen")
                    for b in drawn.indices where b > a { XCTAssertFalse(r.intersects(drawn[b]), "mask \(mask): \(a) covers \(b)") }
                }
                // Opening popup i moves nothing at or above i.
                for i in styles.indices where mask & (1 << i) == 0 && styles[i].collapsed != nil {
                    var opened = items
                    opened[i].visualHeight = open[i]
                    let after = PopupPanel.stackFrames(opened, visible: screen, menuBarBottom: screen.maxY)
                    for j in 0...i where layout[j].shown { XCTAssertEqual(after[j].frame, layout[j].frame, "mask \(mask): opening \(i) moved \(j)") }
                }
            }
        }
    }

    func test_stackFrames_onlyTheFirstIslandHugsTheMenuBar() {
        let two = PopupPanel.stackFrames([item(.island), item(.island)], visible: visible, menuBarBottom: 870)
        XCTAssertEqual(two.map(\.attached), [true, false])
        XCTAssertEqual(two[0].frame.maxY, 870)
        XCTAssertEqual(two[1].frame.maxY, 870 - 40 - 10)
        XCTAssertEqual(PopupPanel.stackFrames([item(.hairline), item(.island)], visible: visible, menuBarBottom: 870).map(\.attached),
                       [false, false])
        // After the Hairline above goes, the Island is first and hugs the menu bar.
        XCTAssertEqual(PopupPanel.stackFrames([item(.island)], visible: visible, menuBarBottom: 870).map(\.attached), [true])
    }

    func test_visualHeight() {
        let content = PopupFixtures.content(.low)
        let island = PopupFeed([PopupState(content, style: .island)])
        island.cardHeight = 200
        XCTAssertEqual(island.visualHeight, 40)
        island.hovering = true
        XCTAssertEqual(island.visualHeight, 200, "a hover-opened popup pushes the ones below down")
        island.hovering = false
        island.isKey = true
        XCTAssertEqual(island.visualHeight, 200)
        island.isKey = false
        island.items[0].failed = "copy"
        XCTAssertEqual(island.visualHeight, 200)
        let thread = PopupFeed(PopupFixtures.thread().map { PopupState($0, style: .thread) })
        thread.cardHeight = 180
        XCTAssertEqual(thread.visualHeight, 180)
        XCTAssertEqual(thread.lead.content.title, "Parcel at the front door", "newest last")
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

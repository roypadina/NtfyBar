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
        XCTAssertEqual(PopupPanel.stackOffsets([152, 152, 152, 152], gap: 10, room: 520), [0, 162, 324, 324])
        XCTAssertEqual(PopupPanel.stackOffsets([152, 152], gap: 10, room: 100), [0, 0])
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
        let island = PopupState(content, style: .island)
        island.cardHeight = 200
        XCTAssertEqual(island.visualHeight, 40)
        island.hovering = true
        XCTAssertEqual(island.visualHeight, 40, "hover opens over the popup below, it doesn't push the stack")
        island.isKey = true
        XCTAssertEqual(island.visualHeight, 200)
        island.isKey = false
        island.failed = "copy"
        XCTAssertEqual(island.visualHeight, 200)
        let hairline = PopupState(content, style: .hairline)
        hairline.cardHeight = 180
        XCTAssertEqual(hairline.visualHeight, 180)
    }

    func test_styleIsFixedForThePopup() {
        let state = PopupState(PopupFixtures.content(.low), style: .island)
        state.content = PopupFixtures.content(.urgent)
        XCTAssertEqual(state.style, .island)
        XCTAssertEqual(PopupState(PopupFixtures.content(.urgent)).style, .hairline, "no style given: the case's default")
    }

    /// The compact styles are always laid out open, so the measured height is the open height (no clipping on hover).
    func test_compactHeightIsTheOpenHeight() {
        for style in [AlertStyle.capsule, .island] {
            for u in PopupUrgency.allCases {
                func height(_ open: Bool) -> CGFloat {
                    let host = NSHostingView(rootView: PopupView(state: PopupState(PopupFixtures.content(u), style: style),
                                                                 perform: { _ in }, relayout: {}, forceOpen: open))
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

    func test_noPanelShortcuts() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/NtfyBarApp")
        for file in ["PopupPanel.swift", "PopupStyles.swift"] {
            let text = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(text.contains(".keyboardShortcut("), "\(file) has a keyboard shortcut")
        }
    }

    // MARK: contrast (WCAG 2), light measured on #ECECEC (the opaque Increase Contrast fill)

    private func rgb(_ color: Color, _ appearance: NSAppearance.Name) -> (Double, Double, Double) {
        var out = (0.0, 0.0, 0.0)
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            let c = NSColor(color).usingColorSpace(.sRGB)!
            out = (c.redComponent, c.greenComponent, c.blueComponent)
        }
        return out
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

    func test_contrast() {
        let hues: [(String, Color)] = [("info", Theme.info), ("success", Theme.success), ("warning", Theme.warning), ("critical", Theme.critical)]
        for (name, hue) in hues {
            for light in [NSAppearance.Name.aqua, .accessibilityHighContrastAqua] {
                XCTAssertGreaterThanOrEqual(ratio(rgb(hue, light), hex(0xECECEC)), 4.5, "\(name) \(light.rawValue) on #ECECEC")
                XCTAssertGreaterThanOrEqual(ratio(rgb(Theme.onSignal, light), rgb(hue, light)), 4.5, "onSignal on \(name) \(light.rawValue)")
            }
            for dark in [NSAppearance.Name.darkAqua, .accessibilityHighContrastDarkAqua] {
                XCTAssertGreaterThanOrEqual(ratio(rgb(hue, dark), hex(0x0D1221)), 4.5, "\(name) \(dark.rawValue) on ink")
                XCTAssertGreaterThanOrEqual(ratio(rgb(hue, dark), hex(0x000000)), 4.5, "\(name) \(dark.rawValue) on Island black")
                XCTAssertGreaterThanOrEqual(ratio(rgb(Theme.onSignal, dark), rgb(hue, dark)), 4.5, "onSignal on \(name) \(dark.rawValue)")
            }
        }
    }
}

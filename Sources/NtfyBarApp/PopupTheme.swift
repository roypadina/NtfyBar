import AppKit
import SwiftUI

// Popup kit, part 1 of 2 (with PopupStyles.swift). App-neutral on purpose: no app types, so both files can move into a
// shared kit unchanged. A THEME is colours, materials, strokes, fonts and radii; a SHAPE (PopupStyles.swift) is layout
// only and reads every colour and font from the theme in the environment.

/// How loud a popup is: picks the theme's signal hue. Never shown by colour alone (every shape adds symbol + word).
enum PopupLevel: String, CaseIterable {
    case info, success, warning, critical
}

/// One popup look. A new theme = one more `static let` plus its entry in `all`; nothing else changes.
struct PopupTheme: Identifiable {
    let id: String
    let name: String

    // Surfaces
    /// Glass = `surfaceTint` over `material`; `opaqueSurface` replaces both under Increase Contrast or Reduce Transparency.
    var material: SwiftUI.Material  // qualified: a host may have its own Material type
    var surfaceTint: Color
    var opaqueSurface: Color
    /// Island's always-dark tab, its text and its Increase Contrast edge.
    var islandFill: Color
    var islandInk: Color

    // Ink and strokes
    var ink: Color
    var secondaryInk: Color
    var stroke: Color          // Hairline and Thread: neutral 1 pt edge, never the signal hue
    var compactStroke: Color   // Capsule's quieter edge
    var strokeWidth: CGFloat
    var contrastStroke: Color  // edges and button outlines under Increase Contrast
    var softFill: Color        // non-filled buttons and bubbles, used with an opacity
    var shadow: Color          // Capsule's own shadow (the others use the panel's)
    var islandShadow: Color

    // Signal
    var info: Color
    var success: Color
    var warning: Color
    var critical: Color
    var onSignal: Color        // text on a signal fill
    var link: Color            // links in the body and the attachment

    // Type (11 pt floor)
    var titleFont: Font            // Hairline title
    var openTitleFont: Font        // Island's open title
    var compactTitleFont: Font     // Capsule title, Island closed title and state word, bubble titles
    var bodyFont: Font
    var metaFont: Font
    var smallFont: Font            // time, tags, bubble header
    var stateFont: Font            // Hairline state word, Thread header
    var badgeFont: Font
    var wordFont: Font             // Capsule's uppercase state word
    var capsuleSymbolFont: Font
    var islandSymbolFont: Font
    var topicFont: Font            // Thread header topic
    var buttonFont: Font
    var plainButtonFont: Font
    var plainProminentButtonFont: Font
    var compactButtonFont: Font    // Thread bubbles

    // Radii (continuous corners)
    var hairlineRadius: CGFloat
    var capsuleRadius: CGFloat
    var islandRadius: CGFloat
    var islandOpenRadius: CGFloat
    var bubbleRadius: CGFloat
    var plainButtonRadius: CGFloat

    func signal(_ level: PopupLevel) -> Color {
        switch level {
        case .info: info
        case .success: success
        case .warning: warning
        case .critical: critical
        }
    }

    static let all: [PopupTheme] = [.nativeGlass]

    /// MeetAlert's "Native Glass": navy ink over material, one signal hue per level. Light contrast is measured on the
    /// opaque surface (#ECECEC, darker than the usual white-tinted glass), dark on the ink.
    static let nativeGlass = PopupTheme(
        id: "nativeGlass", name: "Native Glass",
        material: .regularMaterial,
        surfaceTint: dyn(light: rgb(1, 1, 1, 0.45), dark: rgb(0.05, 0.07, 0.13, 0.55)),
        opaqueSurface: Color(nsColor: .windowBackgroundColor),
        islandFill: .black,
        islandInk: .white,
        ink: .primary,
        // System .secondary (≈50 %) is 3.8:1 on #ECECEC; 62 % clears 4.5:1 on every surface.
        secondaryInk: dyn(light: rgb(0, 0, 0, 0.62), dark: rgb(1, 1, 1, 0.62)),
        stroke: Color.secondary.opacity(0.35),
        compactStroke: Color.primary.opacity(0.12),
        strokeWidth: 1,
        contrastStroke: .primary,
        softFill: .primary,
        shadow: .black.opacity(0.3),
        islandShadow: .black.opacity(0.45),
        info: dyn(light: rgb(0.00, 0.416, 0.522), dark: rgb(0.24, 0.88, 1.00),         // #006A85 / #3DE1FF
                  hcLight: rgb(0.00, 0.35, 0.44), hcDark: rgb(0.50, 0.92, 1.00)),      // #005A70 / #7FEBFF
        success: dyn(light: rgb(0.10, 0.45, 0.20), dark: rgb(0.35, 0.85, 0.48),        // #1A7333 / #59D97A
                     hcLight: rgb(0.08, 0.35, 0.16), hcDark: rgb(0.54, 0.90, 0.63)),   // #145A29 / #8AE6A1
        warning: dyn(light: rgb(0.60, 0.36, 0.00), dark: rgb(1.00, 0.70, 0.14),        // #9A5B00 / #FFB224
                     hcLight: rgb(0.48, 0.28, 0.00), hcDark: rgb(1.00, 0.78, 0.39)),   // #7A4800 / #FFC864
        critical: dyn(light: rgb(0.77, 0.12, 0.09), dark: rgb(1.00, 0.35, 0.31),       // #C41E17 / #FF5A4E
                      hcLight: rgb(0.62, 0.08, 0.06), hcDark: rgb(1.00, 0.54, 0.50)),  // #9E1410 / #FF8A80
        onSignal: dyn(light: .white, dark: rgb(0.05, 0.07, 0.13)),                     // white / ink
        link: dyn(light: rgb(0.00, 0.345, 0.816), dark: rgb(0.42, 0.69, 1.00)),        // #0058D0 / #6CB0FF
        titleFont: .system(size: 15, weight: .medium),
        openTitleFont: .system(size: 15, weight: .semibold),
        compactTitleFont: .system(size: 13, weight: .semibold),
        bodyFont: .system(size: 13),
        metaFont: .system(size: 13),
        smallFont: .system(size: 11),
        stateFont: .system(size: 12, weight: .medium),
        badgeFont: .system(size: 12, weight: .semibold, design: .rounded),
        wordFont: .system(size: 11, weight: .semibold, design: .rounded),
        capsuleSymbolFont: .system(size: 15, weight: .semibold),
        islandSymbolFont: .system(size: 14, weight: .semibold),
        topicFont: .system(size: 12, weight: .semibold, design: .monospaced),
        buttonFont: .system(size: 13, weight: .semibold),
        plainButtonFont: .system(size: 13, weight: .medium),
        plainProminentButtonFont: .system(size: 13, weight: .semibold),
        compactButtonFont: .system(size: 12, weight: .medium),
        hairlineRadius: 10, capsuleRadius: 24, islandRadius: 20, islandOpenRadius: 22, bubbleRadius: 12, plainButtonRadius: 6)

    /// Every colour resolved in `environment`, so NSColor-backed tokens stop following the window (Island: always dark).
    func resolved(in environment: EnvironmentValues) -> PopupTheme {
        func r(_ c: Color) -> Color { Color(c.resolve(in: environment)) }
        var t = self
        t.surfaceTint = r(surfaceTint); t.opaqueSurface = r(opaqueSurface); t.islandFill = r(islandFill); t.islandInk = r(islandInk)
        t.ink = r(ink); t.secondaryInk = r(secondaryInk); t.stroke = r(stroke); t.compactStroke = r(compactStroke)
        t.contrastStroke = r(contrastStroke); t.softFill = r(softFill)
        t.shadow = r(shadow); t.islandShadow = r(islandShadow)
        t.info = r(info); t.success = r(success); t.warning = r(warning); t.critical = r(critical); t.onSignal = r(onSignal)
        t.link = r(link)
        return t
    }
}

private func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}

/// One dynamic colour from a light/dark pair plus optional Increase Contrast variants, flipping like system colours.
private func dyn(light: NSColor, dark: NSColor, hcLight: NSColor? = nil, hcDark: NSColor? = nil) -> Color {
    Color(nsColor: NSColor(name: nil) {
        switch $0.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
        case .darkAqua: dark
        case .accessibilityHighContrastAqua: hcLight ?? light
        case .accessibilityHighContrastDarkAqua: hcDark ?? dark
        default: light
        }
    })
}

private struct PopupThemeKey: EnvironmentKey {
    static let defaultValue = PopupTheme.nativeGlass
}

extension EnvironmentValues {
    var popupTheme: PopupTheme {
        get { self[PopupThemeKey.self] }
        set { self[PopupThemeKey.self] = newValue }
    }
}

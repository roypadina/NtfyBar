import AppKit
import NtfyBarCore
import SwiftUI

/// One dynamic colour from a light/dark pair (plus optional Increase Contrast variants) — same mechanism
/// the system uses for semantic colours, so every Color below flips with the appearance automatically
/// (no @Environment plumbing).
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

/// App colours outside the popup (Settings, History, the Ko-fi card): the popup theme's hues, plus Ko-fi red.
enum Theme {
    /// Panel base tint over .regularMaterial (the Ko-fi card).
    static let ink = PopupTheme.nativeGlass.surfaceTint
    static let info = PopupTheme.nativeGlass.info
    static let warning = PopupTheme.nativeGlass.warning
    static let critical = PopupTheme.nativeGlass.critical
    static let success = PopupTheme.nativeGlass.success
    /// Ko-fi red for the support card. White on #FF5E5B is only 3.0:1, so dark mode keeps the brand red
    /// with ink text (6.3:1), light mode deepens it for white (5.4:1).
    static let kofi = dyn(light: NSColor(red: 0.78, green: 0.19, blue: 0.18, alpha: 1),   // #C8302D
                          dark: NSColor(red: 1.00, green: 0.37, blue: 0.36, alpha: 1),    // #FF5E5B
                          hcLight: NSColor(red: 0.64, green: 0.14, blue: 0.13, alpha: 1), // #A32320
                          hcDark: NSColor(red: 1.00, green: 0.53, blue: 0.51, alpha: 1))  // #FF8783
    static let onSignal = PopupTheme.nativeGlass.onSignal

    static func color(_ accent: PopupContent.Accent) -> Color { PopupTheme.nativeGlass.signal(accent.level) }
}

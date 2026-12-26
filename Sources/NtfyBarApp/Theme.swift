import AppKit
import NtfyBarCore
import PadinaDesignSystem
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

/// How loud a popup is: picks its own colour. Never shown by colour alone (every shape adds symbol + word).
enum PopupLevel: String, CaseIterable {
    case info, success, warning, critical

    var signal: Color {
        switch self {
        case .info: Theme.info
        case .success: Theme.success
        case .warning: Theme.warning
        case .critical: Theme.critical
        }
    }

    /// Words on any signal.
    static let onSignal = Theme.onSignal
}

/// What the design system (PadinaDesignSystem) has no part for: this app's accent, the priority colours and the Ko-fi red.
/// Surfaces, text, type, buttons and cards come from the package.
enum Theme {
    /// The shared look with the indigo of the app's icon. Set on every root view (`PopupView`, `windowLook`).
    static let look = PDTheme(accent: PDAccent(light: 0x4A41BD, dark: 0xB4BCFF))

    // Priorities and plugin accents: this app's own vocabulary, as a fill with `onSignal` words on it.
    static let info = dyn(light: NSColor(red: 0.00, green: 0.416, blue: 0.522, alpha: 1),       // #006A85
                          dark: NSColor(red: 0.24, green: 0.88, blue: 1.00, alpha: 1),          // #3DE1FF
                          hcLight: NSColor(red: 0.00, green: 0.35, blue: 0.44, alpha: 1),       // #005A70
                          hcDark: NSColor(red: 0.50, green: 0.92, blue: 1.00, alpha: 1))        // #7FEBFF
    static let success = dyn(light: NSColor(red: 0.10, green: 0.45, blue: 0.20, alpha: 1),      // #1A7333
                             dark: NSColor(red: 0.35, green: 0.85, blue: 0.48, alpha: 1),       // #59D97A
                             hcLight: NSColor(red: 0.08, green: 0.35, blue: 0.16, alpha: 1),    // #145A29
                             hcDark: NSColor(red: 0.54, green: 0.90, blue: 0.63, alpha: 1))     // #8AE6A1
    static let warning = dyn(light: NSColor(red: 0.60, green: 0.36, blue: 0.00, alpha: 1),      // #9A5B00
                             dark: NSColor(red: 1.00, green: 0.70, blue: 0.14, alpha: 1),       // #FFB224
                             hcLight: NSColor(red: 0.48, green: 0.28, blue: 0.00, alpha: 1),    // #7A4800
                             hcDark: NSColor(red: 1.00, green: 0.78, blue: 0.39, alpha: 1))     // #FFC864
    static let critical = dyn(light: NSColor(red: 0.77, green: 0.12, blue: 0.09, alpha: 1),     // #C41E17
                              dark: NSColor(red: 1.00, green: 0.35, blue: 0.31, alpha: 1),      // #FF5A4E
                              hcLight: NSColor(red: 0.62, green: 0.08, blue: 0.06, alpha: 1),   // #9E1410
                              hcDark: NSColor(red: 1.00, green: 0.54, blue: 0.50, alpha: 1))    // #FF8A80
    /// Words on a signal or the Ko-fi red: white on the deep light-mode fills, ink on the bright dark-mode ones.
    static let onSignal = dyn(light: .white, dark: NSColor(red: 0.05, green: 0.07, blue: 0.13, alpha: 1))
    /// Ko-fi red for the support card. White on #FF5E5B is only 3.0:1, so dark mode keeps the brand red
    /// with ink text (6.3:1), light mode deepens it for white (5.4:1).
    static let kofi = dyn(light: NSColor(red: 0.78, green: 0.19, blue: 0.18, alpha: 1),   // #C8302D
                          dark: NSColor(red: 1.00, green: 0.37, blue: 0.36, alpha: 1),    // #FF5E5B
                          hcLight: NSColor(red: 0.64, green: 0.14, blue: 0.13, alpha: 1), // #A32320
                          hcDark: NSColor(red: 1.00, green: 0.53, blue: 0.51, alpha: 1))  // #FF8783
}

extension PopupContent.Accent {
    var level: PopupLevel {
        switch self {
        case .info: .info
        case .success: .success
        case .warning: .warning
        case .critical: .critical
        }
    }
}

extension View {
    /// The root of an app window or sheet: rounded type for the system's own controls, the accent, the package's background and
    /// system tooltips. Rounded wins over a font's own design, so topic names and commands say `.fontDesign(.monospaced)`.
    func windowLook() -> some View {
        fontDesign(.rounded).tint(Theme.look.accent)
            .scrollContentBackground(.hidden).background(Theme.look.window)
            .environment(\.pdTheme, Theme.look).environment(\.pdFloats, .system)
    }
}

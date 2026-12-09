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

/// Popup look (MeetAlert "Native Glass" palette): one signal hue per accent, ink base over material.
/// Values only — no layout, no behaviour. Light contrast is measured on #ECECEC (windowBackgroundColor, the
/// opaque Increase Contrast fill — darker than the usual white-tinted material), not on pure white.
enum Theme {
    /// Panel base tint over .regularMaterial. Navy-ink, not neutral black.
    static let ink = dyn(light: NSColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 0.45),
                         dark: NSColor(red: 0.05, green: 0.07, blue: 0.13, alpha: 0.55))

    static let info = dyn(light: NSColor(red: 0.00, green: 0.416, blue: 0.522, alpha: 1), // #006A85  5.2:1 on #ECECEC
                          dark: NSColor(red: 0.24, green: 0.88, blue: 1.00, alpha: 1),     // #3DE1FF 12.4:1 on ink
                          hcLight: NSColor(red: 0.00, green: 0.35, blue: 0.44, alpha: 1),  // #005A70
                          hcDark: NSColor(red: 0.50, green: 0.92, blue: 1.00, alpha: 1))   // #7FEBFF
    static let warning = dyn(light: NSColor(red: 0.60, green: 0.36, blue: 0.00, alpha: 1),  // #9A5B00  4.6:1 on #ECECEC
                             dark: NSColor(red: 1.00, green: 0.70, blue: 0.14, alpha: 1),   // #FFB224 10.1:1 on ink
                             hcLight: NSColor(red: 0.48, green: 0.28, blue: 0.00, alpha: 1), // #7A4800
                             hcDark: NSColor(red: 1.00, green: 0.78, blue: 0.39, alpha: 1))  // #FFC864
    static let critical = dyn(light: NSColor(red: 0.77, green: 0.12, blue: 0.09, alpha: 1), // #C41E17  5.0:1 on #ECECEC
                              dark: NSColor(red: 1.00, green: 0.35, blue: 0.31, alpha: 1),  // #FF5A4E  5.5:1 on ink
                              hcLight: NSColor(red: 0.62, green: 0.08, blue: 0.06, alpha: 1), // #9E1410
                              hcDark: NSColor(red: 1.00, green: 0.54, blue: 0.50, alpha: 1))  // #FF8A80
    static let success = dyn(light: NSColor(red: 0.10, green: 0.45, blue: 0.20, alpha: 1),  // #1A7333  5.0:1 on #ECECEC
                             dark: NSColor(red: 0.35, green: 0.85, blue: 0.48, alpha: 1),   // #59D97A 10.0:1 on ink
                             hcLight: NSColor(red: 0.08, green: 0.35, blue: 0.16, alpha: 1), // #145A29
                             hcDark: NSColor(red: 0.54, green: 0.90, blue: 0.63, alpha: 1))  // #8AE6A1
    /// Ko-fi red for the support card. White on #FF5E5B is only 3.0:1, so dark mode keeps the brand red
    /// with ink text (6.3:1), light mode deepens it for white (5.4:1).
    static let kofi = dyn(light: NSColor(red: 0.78, green: 0.19, blue: 0.18, alpha: 1),   // #C8302D
                          dark: NSColor(red: 1.00, green: 0.37, blue: 0.36, alpha: 1),    // #FF5E5B
                          hcLight: NSColor(red: 0.64, green: 0.14, blue: 0.13, alpha: 1), // #A32320
                          hcDark: NSColor(red: 1.00, green: 0.53, blue: 0.51, alpha: 1))  // #FF8783
    /// Ink text on the bright dark-mode fills, white on the deep light-mode fills.
    static let onSignal = dyn(light: .white, dark: NSColor(red: 0.05, green: 0.07, blue: 0.13, alpha: 1))

    static let strokeWidth: CGFloat = 1   // hairline edge (2 under Increase Contrast)

    static let body = Font.system(size: 13)
    static let meta = Font.system(size: 13)
    static let state = Font.system(size: 12, weight: .semibold, design: .rounded)
    static let button = Font.system(size: 13, weight: .semibold)

    static func color(_ accent: PopupContent.Accent) -> Color {
        switch accent {
        case .info: info
        case .success: success
        case .warning: warning
        case .critical: critical
        }
    }
}

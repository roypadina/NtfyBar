import Foundation

/// How a popup looks. Shared vocabulary with MeetAlert; chosen per `PopupUrgency` in Settings › General › Popup style.
public enum AlertStyle: String, Codable, Sendable, CaseIterable {
    case hairline, capsule, island, thread
}

/// Rows in a group of pop-ups (Settings › General › Popup style › Messages in a group).
public enum GroupRows: String, Codable, Sendable, CaseIterable {
    case clickToExpand, alwaysExpanded
}

/// Which case a popup falls in, each with its own style. The ntfy priority decides; popups without one
/// (a plugin's, the flood notice) fall back to their accent.
public enum PopupUrgency: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
    case low, normal = "default", high, urgent

    public static func of(priority: Int?, accent: PopupContent.Accent) -> PopupUrgency {
        if let p = priority {
            return p <= 2 ? .low : p == 3 ? .normal : p == 4 ? .high : .urgent
        }
        switch accent {
        case .info, .success: return .normal
        case .warning: return .high
        case .critical: return .urgent
        }
    }

    /// The default ladder: min, low and default join the Thread; high and urgent pop up on their own as a full card.
    public var defaultStyle: AlertStyle {
        switch self {
        case .low, .normal: .thread
        case .high, .urgent: .hairline
        }
    }
}

extension PopupContent {
    public var urgency: PopupUrgency { .of(priority: priority, accent: accent) }
}

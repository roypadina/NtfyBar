import Foundation

/// The one-line connection state shown at the top of the menu, and in the bell's panel. Never names a topic.
public enum StatusSummary {
    /// Something is wrong: only the user can fix it in Settings, or NtfyBar keeps trying by itself.
    public enum Problem: Equatable, Sendable { case settings, reconnecting }

    public struct Connection: Equatable, Sendable {
        public var text: String
        public var problem: Problem?

        public init(_ text: String, problem: Problem? = nil) { (self.text, self.problem) = (text, problem) }
    }

    public static func connection(config: Config, states: [UUID: NtfyStream.State]) -> Connection {
        let active = config.topics.filter { $0.enabled && TopicConfig.isValidTopicName($0.topic) }
        if active.isEmpty {
            return Connection(config.topics.isEmpty ? localized("No topics yet — add one in Settings") : localized("No active topics"))
        } else if states.values.contains(where: { if case .authFailed = $0 { true } else { false } }) {
            return Connection(localized("Sign-in failed — check Settings › Servers"), problem: .settings)
        } else if states.values.contains(where: { if case .redirected = $0 { true } else { false } }) {
            return Connection(localized("Server redirects — enter its final URL in Settings › Servers"), problem: .settings)
        } else if states.values.contains(where: { if case .reconnecting = $0 { true } else { false } }) {
            return Connection(localized("Reconnecting…"), problem: .reconnecting)
        } else if !states.isEmpty, states.values.allSatisfy({ $0 == .connected }) {
            return Connection(active.count == 1 ? localized("Connected · 1 topic") : localized("Connected · \(active.count) topics"))
        }
        return Connection(localized("Connecting…"))
    }

    /// "Paused until 14:30", "Paused until resumed"; nil while nothing is paused.
    public static func paused(config: Config, now: Date) -> String? {
        guard let until = config.pausedUntil, until > now else { return nil }
        return until == .distantFuture ? localized("Paused until resumed") : localized("Paused until \(until.formatted(date: .omitted, time: .shortened))")
    }

    public static func line(config: Config, states: [UUID: NtfyStream.State], now: Date) -> String {
        [paused(config: config, now: now), connection(config: config, states: states).text].compactMap { $0 }.joined(separator: " · ")
    }
}

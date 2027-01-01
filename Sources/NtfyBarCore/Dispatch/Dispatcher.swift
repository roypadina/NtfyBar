import Foundation

/// Flood guard: more than `threshold` live messages on one topic within `window` seconds starts a
/// burst; while it lasts, popups collapse into one summary popup. The burst ends after `window`
/// seconds without a message on that topic.
public struct FloodGuard: Sendable {
    public var threshold = 5
    public var window: TimeInterval = 10

    private struct TopicState: Sendable {
        var recent: [Date] = []
        var last: Date?
        var burstID: UUID?
        var suppressed = 0
    }

    private var topics: [UUID: TopicState] = [:]

    public init(threshold: Int = 5, window: TimeInterval = 10) {
        self.threshold = threshold
        self.window = window
    }

    /// nil = show normally; n = collapsed, n messages folded into the summary so far.
    public mutating func record(_ topicId: UUID, at now: Date) -> Int? {
        var st = topics[topicId] ?? TopicState()
        if let last = st.last, now.timeIntervalSince(last) >= window { st = TopicState() }
        st.recent = st.recent.filter { now.timeIntervalSince($0) < window } + [now]
        st.last = now
        if st.burstID != nil || st.recent.count > threshold {
            if st.burstID == nil { st.burstID = UUID() }
            st.suppressed += 1
        }
        topics[topicId] = st
        return st.burstID == nil ? nil : st.suppressed
    }

    fileprivate func burstID(for topicId: UUID) -> UUID? { topics[topicId]?.burstID }
}

/// Decides the effects of one stored message. Pure apart from its own counters: no AppKit, no I/O.
@MainActor
public final class Dispatcher {
    public var rules: RuleEngine
    private var flood: FloodGuard

    public func floodID(for topicId: UUID) -> UUID? { flood.burstID(for: topicId) }
    private var catchUpCounts: [UUID: Int] = [:]

    public init(rules: RuleEngine = RuleEngine(), flood: FloodGuard = FloodGuard()) {
        self.rules = rules
        self.flood = flood
    }

    public struct Decision: Equatable, Sendable {
        public let effects: [Effect]
        public let notShown: String?
    }

    public func handle(_ m: Message, config: Config, now: Date) -> [Effect] {
        decide(m, config: config, now: now).effects
    }

    public func decide(_ m: Message, config: Config, now: Date) -> Decision {
        guard let topic = config.topic(m.topicId) else { return Decision(effects: [], notShown: nil) }
        if m.isCatchUp && !topic.processMissed {
            recordMissed(topicId: m.topicId)
            return Decision(effects: [], notShown: "away")
        }
        let outcome = rules.evaluate(m, topic: topic, config: config)
        var effects = outcome.skipTopicDefaults ? [] : plan(m, topic: topic, config: config)
        effects += outcome.effects
        let hadAlert = effects.contains(where: Self.isAlert)
        var notShown = hadAlert ? nil : "off"

        // Flood guard (live or processMissed messages only — plain catch-up returned above): during a
        // burst, banners, popups and sounds collapse into one notice + one counting popup.
        if hadAlert, let collapsed = flood.record(m.topicId, at: now) {
            notShown = "flood"
            let hadPopup = effects.contains(where: Self.isPopup)
            let hadNotify = effects.contains { if case .notify = $0 { true } else { false } }
            effects.removeAll { Self.isAlert($0) || Self.isSound($0) }
            if collapsed == 1, hadNotify { effects.append(.floodNotification(topicId: m.topicId, label: topic.localizedLabel)) }
            if hadPopup { effects.append(.summaryPopup(topicId: m.topicId, label: topic.localizedLabel, count: collapsed)) }
        }
        let muted = topic.isMuted(at: now)
        if muted { effects.removeAll(where: \.isMutable) }
        let paused = config.isPaused(at: now)
        if paused { effects.removeAll(where: \.interrupts) }
        if hadAlert {
            if muted { notShown = "muted" }
            else if paused { notShown = "paused" }
        }
        if !effects.contains(where: { if case .notify = $0 { true } else { false } }) {
            effects.removeAll {
                if case let .attachment(message, _) = $0 { return !AttachmentFile.autoDownloadAllowed(size: message.ntfy.attachment?.size) }
                return false
            }
        }
        return Decision(effects: effects, notShown: notShown)
    }

    /// One "N messages while away" notification per topic, for catch-up messages collected since
    /// the last flush. The engine calls this shortly after the replay burst ends.
    public func flushCatchUp(config: Config, now: Date) -> [Effect] {
        defer { catchUpCounts.removeAll() }
        guard !config.isPaused(at: now) else { return [] }
        return catchUpCounts.sorted { $0.key.uuidString < $1.key.uuidString }.compactMap { topicId, count in
            guard let topic = config.topic(topicId), !topic.isMuted(at: now), Self.actsOnMessages(topic) else { return nil }
            return .summaryNotification(topicId: topicId, label: topic.localizedLabel, count: count)
        }
    }

    /// Any topic-level effect at all: a topic that does nothing but keep History stays silent.
    private static func actsOnMessages(_ t: TopicConfig) -> Bool {
        t.notifiesSomewhere || t.popsUpSomewhere || t.copyToClipboard || t.downloadAttachments
            || !(t.command?.command.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
    }

    func recordMissed(topicId: UUID) { catchUpCounts[topicId, default: 0] += 1 }

    public var hasPendingCatchUp: Bool { !catchUpCounts.isEmpty }

    /// The topic's plan for one message (its priority's band, then the topic-level extras). No rules,
    /// no flood or pause handling, no counters.
    public func plan(_ m: Message, topic: TopicConfig, config: Config) -> [Effect] {
        var effects: [Effect] = []
        let band = topic.band(m.priority)
        if band.showsNotification { effects.append(.notify(m, label: topic.localizedLabel)) }
        if band.showsPopup {
            var cardEffects: [Effect]?
            if let card = topic.popup.card {
                do {
                    cardEffects = try rules.registry.run(card.providerId, ProviderContext(message: m, topic: topic, config: config), card.params).effects
                } catch {
                    Log.dispatch.error("topic card \(card.providerId, privacy: .public): \(String(describing: error), privacy: .private)")
                }
            }
            effects += cardEffects ?? [.popup(PopupRequest(message: m, label: topic.localizedLabel,
                                                           settings: topic.popup.settings(timeoutSec: band.timeoutSec)))]
        }
        if let sound = band.sound, !sound.isEmpty { effects.append(.playSound(sound)) }
        if topic.copyToClipboard { effects.append(.copy(m.body)) }
        if let e = Self.attachmentEffect(m, topic: topic) { effects.append(e) }
        if let command = topic.command, !command.command.trimmingCharacters(in: .whitespaces).isEmpty {
            effects.append(.runCommand(command, m, label: topic.displayLabel))
        }
        return effects
    }

    /// Text goes first (above); the file is copied `copyGapSec` later when both are on.
    static func attachmentEffect(_ m: Message, topic: TopicConfig) -> Effect? {
        guard topic.downloadAttachments, m.ntfy.attachment != nil else { return nil }
        return .attachment(m, copyAfterSec: topic.copyAttachment ? (topic.copyToClipboard ? AttachmentFile.copyGapSec : 0) : nil)
    }

    private static func isPopup(_ e: Effect) -> Bool {
        switch e {
        case .popup, .pluginPopup: true
        default: false
        }
    }

    static func isAlert(_ e: Effect) -> Bool {
        switch e {
        case .popup, .pluginPopup, .notify: true
        default: false
        }
    }

    private static func isSound(_ e: Effect) -> Bool {
        if case .playSound = e { return true }
        return false
    }
}

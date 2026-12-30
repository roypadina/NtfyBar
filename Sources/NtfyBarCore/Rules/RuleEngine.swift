import Foundation

public struct RuleOutcome: Equatable, Sendable {
    public var effects: [Effect] = []
    public var skipTopicDefaults = false

    public init(effects: [Effect] = [], skipTopicDefaults: Bool = false) {
        self.effects = effects
        self.skipTopicDefaults = skipTopicDefaults
    }
}

/// Every enabled rule whose topic scope and conditions match runs, top to bottom. A rule with no
/// conditions never matches. A failing provider (bad params, plugin error) counts as "no match"
/// for a condition and is skipped for an action — logged, never fatal.
@MainActor
public struct RuleEngine {
    public var rules: [Rule]
    public let registry: ProviderRegistry

    public init(rules: [Rule] = [], registry: ProviderRegistry = ProviderRegistry()) {
        self.rules = rules
        self.registry = registry
    }

    public func evaluate(_ m: Message, topic: TopicConfig, config: Config) -> RuleOutcome {
        evaluate(m, topic: topic, config: config, deadline: ContinuousClock().now.advanced(by: .milliseconds(100)))
    }

    func evaluate(_ m: Message, topic: TopicConfig, config: Config, deadline: ContinuousClock.Instant) -> RuleOutcome {
        var ctx = ProviderContext(message: m, topic: topic, config: config)
        ctx.regexDeadline = deadline
        var outcome = RuleOutcome()
        for rule in rules {
            guard ContinuousClock().now < deadline else { break }
            guard rule.applies(to: topic.id), matches(rule, ctx, deadline: deadline) else { continue }
            if rule.skipTopicDefaults, rule.actions.isEmpty { outcome.skipTopicDefaults = true }
            for step in rule.actions {
                do {
                    let out = try registry.run(step.providerId, ctx, step.params)
                    outcome.effects += out.effects
                    if rule.skipTopicDefaults || out.suppressDefaults { outcome.skipTopicDefaults = true }
                } catch {
                    Log.dispatch.error("rule \"\(rule.name, privacy: .private)\" action \(step.providerId, privacy: .public): \(String(describing: error), privacy: .private)")
                }
            }
        }
        return outcome
    }

    private func matches(_ rule: Rule, _ ctx: ProviderContext, deadline: ContinuousClock.Instant) -> Bool {
        guard !rule.conditions.isEmpty else { return false }
        for step in rule.conditions {
            guard ContinuousClock().now < deadline else { return false }
            let matched: Bool
            do {
                matched = try registry.evaluate(step.providerId, ctx, step.params)
            } catch {
                Log.dispatch.error("rule \"\(rule.name, privacy: .private)\" condition \(step.providerId, privacy: .public): \(String(describing: error), privacy: .private)")
                matched = false
            }
            guard ContinuousClock().now < deadline else { return false }
            if rule.matchMode == .all, !matched { return false }
            if rule.matchMode == .any, matched { return true }
        }
        return rule.matchMode == .all
    }
}

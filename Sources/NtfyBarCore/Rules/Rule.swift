import Foundation

/// One condition or action in a rule: a provider id plus its parameters.
public struct RuleStep: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var providerId: String
    public var params: Params

    public init(id: UUID = UUID(), _ providerId: String, _ params: Params = [:]) {
        self.id = id
        self.providerId = providerId
        self.params = params
    }

    private enum CodingKeys: String, CodingKey { case id, providerId, params }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        providerId = c.value(.providerId, "")
        params = c.value(.params, [:])
    }
}

public struct Rule: Codable, Equatable, Sendable, Identifiable {
    public enum MatchMode: String, Codable, Sendable, CaseIterable { case all, any }

    /// Stands in for a scope that could not be read: an empty list would mean every topic.
    public static let noTopic = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    public var id: UUID
    public var name: String
    public var enabled = true
    /// Empty = every topic.
    public var topicIds: [UUID] = []
    public var matchMode: MatchMode = .all
    public var conditions: [RuleStep] = []
    public var actions: [RuleStep] = []
    public var skipTopicDefaults = false

    public init(id: UUID = UUID(), name: String, topicIds: [UUID] = [], matchMode: MatchMode = .all,
                conditions: [RuleStep] = [], actions: [RuleStep] = [], skipTopicDefaults: Bool = false, enabled: Bool = true) {
        self.id = id
        self.name = name
        self.topicIds = topicIds
        self.matchMode = matchMode
        self.conditions = conditions
        self.actions = actions
        self.skipTopicDefaults = skipTopicDefaults
        self.enabled = enabled
    }

    public var shownName: String {
        switch name {
        case "New rule": localized("New rule")
        case "Untitled rule": localized("Untitled rule")
        default: name
        }
    }

    func applies(to topicId: UUID) -> Bool {
        enabled && (topicIds.isEmpty || (topicId != Self.noTopic && topicIds.contains(topicId)))
    }

    private enum CodingKeys: String, CodingKey { case id, name, enabled, topicIds, matchMode, conditions, actions, skipTopicDefaults }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        name = c.value(.name, "Untitled rule")
        enabled = c.value(.enabled, true)
        if c.contains(.topicIds) {
            if let values = try? c.decode([JSONValue].self, forKey: .topicIds) {
                topicIds = values.compactMap {
                    guard case let .string(text) = $0 else { return nil }
                    return UUID(uuidString: text)
                }
                if !values.isEmpty && topicIds.isEmpty {
                    topicIds = [Self.noTopic]
                    enabled = false
                }
            } else {
                topicIds = [Self.noTopic]
                enabled = false
            }
        }
        matchMode = c.value(.matchMode, .all)
        conditions = c.value(.conditions, [])
        actions = c.value(.actions, [])
        skipTopicDefaults = c.value(.skipTopicDefaults, false)
    }
}

/// rules.json — hand-editable ("Edit rules file…").
public struct RulesFile: Codable, Equatable, Sendable {
    public var schemaVersion = 1
    public var rules: [Rule] = []

    public init(rules: [Rule] = []) {
        self.rules = rules
    }

    /// A topic was removed: drop it from every rule.
    public static func detachTopic(_ id: UUID, from rules: inout [Rule]) {
        // A rule left with no topics would apply to every topic: switch it off and keep the old id, so that turning it on again can't do that either.
        for i in rules.indices where rules[i].topicIds.contains(id) {
            let remaining = rules[i].topicIds.filter { $0 != id }
            if remaining.isEmpty { rules[i].enabled = false }
            else { rules[i].topicIds = remaining }
        }
    }

    private enum CodingKeys: String, CodingKey { case schemaVersion, rules }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = c.value(.schemaVersion, 1)
        rules = try c.decodeIfPresent([Rule].self, forKey: .rules) ?? []
    }
}

extension ConfigStore {
    public func loadRules() -> RulesFile { load(RulesFile.self, from: rulesURL) ?? RulesFile() }
    public func saveRules(_ rules: RulesFile) throws { try save(rules, to: rulesURL) }
}

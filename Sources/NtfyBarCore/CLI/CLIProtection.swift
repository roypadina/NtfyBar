import Foundation

public enum CLIProtection: Equatable, Sendable {
    case free
    case protected([String])
    case userOnly([String])
}

public enum CLIHostChange: Equatable, Sendable {
    case none
    case system(key: String, value: JSONValue)
    case generatedTopic(id: UUID, name: String)
    case unknown
}

extension CLI {
    public static func protection(before: CLIState, config after: Config, rules: [Rule],
                                  host: CLIHostChange = .none) -> CLIProtection {
        var user: [String] = []
        var guarded: [String] = []
        let config = before.config
        let settings = CLICatalog.settings
        let topicKeys = CLICatalog.topics
        func requiresSwitch(_ key: String) { guarded.append(key) }
        func onlyUser(_ reason: String) { user.append(reason) }

        switch host {
        case .none, .generatedTopic: break
        case .unknown: onlyUser("Make this change in Settings.")
        case let .system(key, value):
            let keys = CLICatalog.system(before)
            guard let setting = keys.first(where: { $0.key == "system." + key }),
                  case .bool = value, config == after, rules == before.rules else {
                return .userOnly(["Make this change in Settings › General."])
            }
            let old = setting.read(config)
            if old != value {
                if key == "usageData", value == .bool(true) {
                    onlyUser("Only the user can turn on usage data in Settings › General.")
                } else if setting.protection == "off", value == .bool(false) {
                    requiresSwitch(setting.key)
                }
            }
        }

        var remaining = config
        for key in settings where key.write != nil {
            if direction(key.protection, old: key.read(config), new: key.read(after)) { requiresSwitch(key.key) }
            key.copy(&remaining, after)
        }
        remaining.pausedUntil = after.pausedUntil
        if config.commands != after.commands { onlyUser("Change commands.allowProtected in Settings › General.") }
        remaining.commands = after.commands

        var plugins = config.plugins
        if plugins.disabledIds != after.plugins.disabledIds {
            let changed = Set(plugins.disabledIds).symmetricDifference(after.plugins.disabledIds)
            if changed.isEmpty || Set(after.plugins.disabledIds).count != after.plugins.disabledIds.count {
                onlyUser("Manage plugins in Settings › Plugins.")
            }
            for id in changed.sorted() {
                guard let package = before.live?.plugins.first(where: { $0.id == id && $0.state != .invalid }),
                      let manifest = package.manifest, PluginManifest.isValidId(id) else {
                    onlyUser("Manage this plugin in Settings › Plugins.")
                    continue
                }
                if !after.plugins.disabledIds.contains(id), !consented(package, manifest: manifest, config: config) {
                    onlyUser("Allow this plugin in Settings › Plugins before turning it on.")
                }
                requiresSwitch("plugins")
            }
            plugins.disabledIds = after.plugins.disabledIds
        }
        if plugins != after.plugins { onlyUser("Change plugin consent, permissions and sources in Settings › Plugins.") }
        remaining.plugins = after.plugins

        if !validIDs(config.servers.map(\.id), after.servers.map(\.id)) {
            onlyUser("Remove or reorder servers in Settings › Servers.")
        }
        for server in after.servers {
            let old = config.server(server.id)
            if let old {
                if old.url != server.url { onlyUser("Change the server address in Settings › Servers.") }
                if old.auth != server.auth || old.loginFor != server.loginFor {
                    if server.auth == .none { onlyUser("Sign out in Settings › Servers.") }
                    else if old.auth != .none || before.unreadableSignIns.contains(server.id)
                        || after.topics.contains(where: { $0.serverId == server.id }) {
                        requiresSwitch("sign-in")
                    }
                    var checked = old
                    checked.url = server.url
                    checked.auth = server.auth
                    checked.loginFor = server.loginFor
                    if checked != server { onlyUser("Change this server in Settings › Servers.") }
                } else if old.url == server.url, old != server {
                    onlyUser("Change this server in Settings › Servers.")
                }
            } else {
                if server.baseURL == nil || server != ServerConfig(id: server.id, url: server.url, auth: server.auth)
                    || config.topics.contains(where: { $0.serverId == server.id }) {
                    onlyUser("Add this server in Settings › Servers.")
                }
            }
        }
        remaining.servers = after.servers

        if !validIDs(config.topics.map(\.id), after.topics.map(\.id)) {
            onlyUser("Remove or reorder topics in Settings › Topics.")
        }
        for topic in after.topics {
            guard let old = config.topic(topic.id) else {
                let expected = TopicConfig(id: topic.id, serverId: topic.serverId, topic: topic.topic, label: topic.label)
                if topic != expected || !TopicConfig.isValidTopicName(topic.topic) || after.server(topic.serverId)?.baseURL == nil {
                    onlyUser("Add this topic in Settings › Topics.")
                }
                if host != .generatedTopic(id: topic.id, name: topic.topic) { requiresSwitch("topic name") }
                if rules.contains(where: { $0.applies(to: topic.id) && automates($0) }) {
                    requiresSwitch("topic automation")
                }
                continue
            }
            var checked = old
            for key in topicKeys {
                key.copy(&checked, topic)
                let previous = key.read(old), next = key.read(topic)
                guard previous != next else { continue }
                switch key.key {
                case "copyToClipboard", "copyAttachment", "downloadAttachments", "copyLatestHotkey":
                    if next != .bool(false), next != .null, !config.commandsMayRead(old) || !after.commandsMayRead(topic) {
                        onlyUser("\(key.key) needs permission to read this topic in Settings › Topics.")
                    }
                case "sendClipboardHotkey":
                    if next == .null { requiresSwitch(key.key) }
                    else { onlyUser("Set sendClipboardHotkey in Settings › Topics.") }
                case "enabled":
                    if !topic.enabled || topic.copyToClipboard || topic.copyAttachment || topic.downloadAttachments || topic.command != nil || topic.runLatestCommand != nil || topic.popup.card != nil
                        || HotkeyAction.allCases.contains(where: { topic.hotkey($0) != nil })
                        || rules.contains(where: { $0.applies(to: topic.id) && automates($0) }) {
                        requiresSwitch("enabled")
                    }
                case _ where key.key.hasSuffix(".show"):
                    let popupModes: [JSONValue] = [.string("popup"), .string("both")]
                    if next == .string("nothing")
                        || (topic.popup.card != nil && !popupModes.contains(previous) && popupModes.contains(next)) {
                        requiresSwitch(key.key)
                    }
                default:
                    if direction(key.protection, old: previous, new: next) { requiresSwitch(key.key) }
                }
            }
            // Missing bands and default bands have identical effects. Preserve unrelated data.
            for priority in TopicConfig.priorities where topic.alerts[String(priority)] == nil {
                checked.alerts[String(priority)] = nil
            }
            checked.mutedUntil = topic.mutedUntil
            if old.topic != topic.topic || old.serverId != topic.serverId {
                onlyUser("Change a topic's name or server in Settings › Topics.")
            }
            if old.commandsReadFor != topic.commandsReadFor || old.commandsSendFor != topic.commandsSendFor {
                onlyUser("Change command permissions in Settings › Topics.")
            }
            if old.command != topic.command || old.runLatestCommand != topic.runLatestCommand {
                onlyUser("Change topic commands in Settings › Topics.")
            }
            if old.popup.card != topic.popup.card { onlyUser("Change the popup card in Settings › Topics.") }
            checked.topic = topic.topic
            checked.serverId = topic.serverId
            checked.commandsReadFor = topic.commandsReadFor
            checked.commandsSendFor = topic.commandsSendFor
            checked.command = topic.command
            checked.runLatestCommand = topic.runLatestCommand
            checked.popup.card = topic.popup.card
            if checked != topic { onlyUser("Change this topic in Settings › Topics.") }
        }
        remaining.topics = after.topics
        if remaining != after { onlyUser("Make this change in Settings.") }

        if Set(rules.map(\.id)).count != rules.count || (after != config && rules != before.rules) {
            onlyUser("Make these changes separately in Settings.")
        }
        if before.rules.contains(where: { old in !rules.contains(where: { $0.id == old.id }) }) {
            requiresSwitch("removing a rule")
        }
        for rule in rules {
            let old = before.rules.first { $0.id == rule.id }
            guard old != rule else { continue }
            let classification = ruleClass(rule)
            if rule.enabled && (classification.kind == .user || old.map { ruleClass($0).kind == .user } == true) {
                onlyUser("Switch on a rule with a user step in Settings › Rules.")
            }
            if (old?.enabled == true && old.map(skipsPlan) == true) || (rule.enabled && skipsPlan(rule)) {
                requiresSwitch("skipping the topic's plan")
            }
            // Copy the explicitly supported fields so newly added model fields fail closed.
            var checked = Rule(id: rule.id, name: rule.name, topicIds: rule.topicIds, matchMode: rule.matchMode,
                               conditions: rule.conditions, actions: rule.actions, skipTopicDefaults: rule.skipTopicDefaults,
                               enabled: rule.enabled)
            if let old {
                checked = old
                checked.name = rule.name
                checked.topicIds = rule.topicIds
                checked.matchMode = rule.matchMode
                checked.conditions = rule.conditions
                checked.actions = rule.actions
                checked.skipTopicDefaults = rule.skipTopicDefaults
                checked.enabled = rule.enabled
            }
            if checked != rule { onlyUser("Edit this rule in Settings › Rules.") }
        }

        if !user.isEmpty { return .userOnly(unique(user)) }
        if !guarded.isEmpty { return .protected(unique(guarded)) }
        return .free
    }

    private static func direction(_ word: String, old: JSONValue, new: JSONValue) -> Bool {
        guard old != new else { return false }
        switch word {
        case "yes": return true
        case "on": return new == .bool(true)
        case "off": return new == .bool(false)
        case "up", "down":
            guard case let .number(a) = old, case let .number(b) = new else { return true }
            return word == "up" ? b > a : b < a
        default: return false
        }
    }

    private static func validIDs(_ old: [UUID], _ new: [UUID]) -> Bool {
        Set(new).count == new.count && new.starts(with: old)
    }

    static func unique<T: Hashable>(_ values: [T]) -> [T] {
        var seen: Set<T> = []
        return values.filter { seen.insert($0).inserted }
    }

    static func consented(_ package: PluginManager.Package, manifest: PluginManifest, config: Config) -> Bool {
        guard let grant = config.plugins.grants[manifest.id], grant.source == package.source.key else { return false }
        return Set(manifest.permissions).isSubset(of: Set(grant.consented))
    }

    enum RuleKind: String { case free, protected, user }

    static func skipsPlan(_ rule: Rule) -> Bool {
        rule.skipTopicDefaults || rule.actions.contains(where: { $0.providerId == "builtin.ignore" })
    }

    static func stepClass(_ step: RuleStep, kind: ProviderKind) -> (kind: RuleKind, reason: String?) {
        switch (kind, step.providerId) {
        case (.condition, "builtin.priority"), (.condition, "builtin.titleContains"),
             (.condition, "builtin.messageContains"), (.condition, "builtin.hasTag"),
             (.condition, "builtin.hasClick"), (.condition, "builtin.hasAttachment"), (.condition, "builtin.isJSON"),
             (.action, "builtin.notify"), (.action, "builtin.playSound"):
            return (.free, nil)
        // A slow pattern holds up the app, and how long shows what a message says. So the user reads it first.
        case (.condition, "builtin.titleRegex"), (.condition, "builtin.messageRegex"): return (.user, "has a regular expression")
        case (.action, "builtin.popup") where step.params["buttonLabel"] == nil && step.params["buttonURL"] == nil:
            return (.free, nil)
        case (.action, "builtin.ignore"): return (.protected, "skips the topic's plan")
        case (.action, "builtin.runCommand"), (.action, "builtin.runShortcut"): return (.user, "runs a command")
        case (.action, "builtin.openClick"), (.action, "builtin.openURL"), (.action, "builtin.popup"): return (.user, "opens a URL")
        case (.action, "builtin.publish"): return (.user, "sends a message")
        case (.action, "builtin.copy"): return (.user, "copies to the clipboard")
        default: return (.user, "has a plugin or unknown step")
        }
    }

    /// More than showing something: a regular expression alone does not count.
    private static func automates(_ rule: Rule) -> Bool {
        rule.conditions.contains { !["builtin.titleRegex", "builtin.messageRegex"].contains($0.providerId) && stepClass($0, kind: .condition).kind == .user }
            || rule.actions.contains { stepClass($0, kind: .action).kind == .user }
    }

    static func ruleClass(_ rule: Rule) -> (kind: RuleKind, why: [String]) {
        let classes = rule.conditions.map { stepClass($0, kind: .condition) }
            + rule.actions.map { stepClass($0, kind: .action) }
        let kind: RuleKind = classes.contains(where: { $0.kind == .user }) ? .user
            : skipsPlan(rule) ? .protected : .free
        return (kind, unique(classes.compactMap(\.reason) + (rule.skipTopicDefaults ? ["skips the topic's plan"] : [])))
    }
}

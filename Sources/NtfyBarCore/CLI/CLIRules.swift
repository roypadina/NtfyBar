import Foundation

extension CLI {
    static func rules(_ command: Command, input: String?, state: CLIState, context: CLIContext) throws -> Outcome {
        let args = command.operands
        switch command.subcommand {
        case "list": return answer(.array(state.rules.map { ruleRow($0, details: false, state: state) }), command, state)
        case "show": return answer(ruleRow(try rule(args[0], state), details: true, state: state), command, state)
        case "steps": return answer(.array((state.live?.steps ?? []).map(stepDescriptor)), command, state)
        case "add":
            let json = try readJSON(input)
            let entries = json.array ?? [json]
            guard !entries.isEmpty else { throw CLIProblem("invalid", "Give at least one rule.") }
            guard state.rules.count + entries.count <= 200 else { throw CLIProblem("invalid", "Commands can add rules up to 200 in total.") }
            var updated = state.rules
            var notes: [String] = []
            var changes: [Change] = []
            for entry in entries {
                let id = context.newID()
                guard id != Rule.noTopic, !updated.contains(where: { $0.id == id }) else {
                    throw CLIProblem("failed", "Couldn't make a new rule id.")
                }
                let rule = try readRule(entry, id: id, old: nil, state: state, context: context, notes: &notes)
                updated.append(rule)
                changes.append(.init("rules.\(id.uuidString)", .null, ruleRow(rule, details: false, state: state)))
            }
            return try change(command, state, rules: updated, changes: changes, notes: notes)
        case "replace", "on", "off", "move", "remove":
            let old = try rule(args[0], state)
            try cleanEdit(old.id, "rule", state)
            guard let index = state.rules.firstIndex(where: { $0.id == old.id }) else {
                throw CLIProblem("unknown", "No rule with that id or name. See: ntfybar rules list")
            }
            let key = "rules.\(old.id.uuidString)"
            var updated = state.rules
            var notes: [String] = []
            let edits: [Change]
            switch command.subcommand {
            case "replace":
                let replacement = try readRule(try readJSON(input), id: old.id, old: old, state: state, context: context, notes: &notes)
                updated[index] = replacement
                let before = ruleRow(old, details: true, state: state), after = ruleRow(replacement, details: true, state: state)
                edits = [.init(key, before, after)]
                if before == after, old != replacement { notes.append("Rule updated.") }
            case "on", "off":
                let enable = command.subcommand == "on"
                updated[index].enabled = enable
                edits = [.init(key + ".enabled", .bool(old.enabled), .bool(enable))]
            case "remove":
                updated.remove(at: index)
                edits = [.init(key, ruleRow(old, details: false, state: state), .null)]
            default:
                updated.remove(at: index)
                let destination: Int
                if let raw = command.options["to"], let position = Int(raw) {
                    guard position <= state.rules.count else { throw CLIProblem("invalid", "The rule position is out of range.") }
                    destination = position - 1
                } else if let reference = command.options["before"] ?? command.options["after"] {
                    let anchor = try rule(reference, state)
                    if anchor.id == old.id { destination = index }
                    else if let anchorIndex = updated.firstIndex(where: { $0.id == anchor.id }) {
                        destination = anchorIndex + (command.options["after"] != nil ? 1 : 0)
                    } else { throw CLIProblem("unknown", "No rule with that id or name. See: ntfybar rules list") }
                } else { throw CLIProblem("invalid", "Give the rule a new position.") }
                updated.insert(old, at: destination)
                edits = [.init(key + ".position", CLIOutput.number(index + 1), CLIOutput.number(destination + 1))]
            }
            return try change(command, state, rules: updated, changes: edits, notes: notes)
        default: throw CLIProblem("usage", "See ntfybar rules --help.", exit: 2)
        }
    }

    private static func ruleRow(_ rule: Rule, details: Bool, state: CLIState) -> JSONValue {
        let classification = ruleClass(rule)
        let conditions: JSONValue
        let actions: JSONValue
        if details {
            let redactor = state.redactor()
            conditions = .array(rule.conditions.map { stepRow($0, redactor: redactor) })
            actions = .array(rule.actions.map { stepRow($0, redactor: redactor) })
        } else {
            conditions = CLIOutput.number(rule.conditions.count)
            actions = CLIOutput.number(rule.actions.count)
        }
        return .object([
            "id": .string(rule.id.uuidString), "name": .string(rule.name), "enabled": .bool(rule.enabled),
            "topicIds": CLIOutput.strings(rule.topicIds.map(\.uuidString)), "matchMode": .string(rule.matchMode.rawValue),
            "conditions": conditions, "actions": actions,
            "skipTopicDefaults": .bool(rule.skipTopicDefaults), "class": .string(classification.kind.rawValue),
            "why": CLIOutput.strings(classification.why)
        ])
    }

    static func hidesParam(_ key: String, _ value: JSONValue, provider: String) -> Bool {
        func containsURL(_ value: JSONValue) -> Bool {
            switch value {
            case let .string(s): return s.contains("://")
            case let .array(a): return a.contains(where: containsURL)
            case let .object(o): return o.contains { hidesParam($0.key, $0.value, provider: provider) }
            default: return false
            }
        }
        return key == "command" || key == "buttonURL" || (key == "template" && provider == "builtin.openURL")
            || key.contains("://") || containsURL(value)
    }

    private static func stepRow(_ step: RuleStep, redactor: CLIRedactor) -> JSONValue {
        var params: Params = [:]
        var hidden: [String] = []
        for key in step.params.keys.sorted() {
            guard let value = step.params[key] else { continue }
            if hidesParam(key, value, provider: step.providerId) || redactor.changesParam(value) {
                hidden.append(key)
            } else {
                params[key] = value
            }
        }
        return .object(["id": .string(step.id.uuidString), "providerId": .string(step.providerId),
                        "params": .object(params), "hidden": CLIOutput.strings(hidden)])
    }

    private static func stepDescriptor(_ entry: CLIState.Step) -> JSONValue {
        let step = entry.descriptor
        let plugin = step.packageId != nil && step.packageId != "builtin"
        let className = plugin ? "user" : stepClass(RuleStep(id: Rule.noTopic, step.id), kind: step.kind).kind.rawValue
        let required = requiredKeys(step.id).union(entry.required)
        let validID = !plugin || PluginManifest.isValidId(step.id)
        let pluginID = plugin ? step.packageId.flatMap { PluginManifest.isValidId($0) ? $0 : nil } : nil
        var outside: [String: JSONValue] = [:]
        if plugin {
            outside["name"] = .string(step.name)
            if !validID { outside["id"] = .string(step.id) }
            if pluginID == nil { outside["plugin"] = step.packageId.map(JSONValue.string) }
            if step.params.contains(where: { !validPluginKey($0.key) }) {
                outside["keys"] = .array(step.params.map { validPluginKey($0.key) ? .null : .string($0.key) })
            }
            if step.params.contains(where: { $0.choices != nil }) {
                outside["choices"] = .array(step.params.map { $0.choices.map(CLIOutput.strings) ?? .null })
            }
        }
        return .object([
            "id": validID ? .string(step.id) : .null, "kind": .string(step.kind.rawValue),
            "name": plugin ? .null : .string(builtinName(step.id) ?? step.name),
            "class": .string(className), "available": .bool(entry.available),
            "plugin": pluginID.map(JSONValue.string) ?? .null,
            "params": .array(step.params.map { param in
                .object(["key": !plugin || validPluginKey(param.key) ? .string(param.key) : .null, "type": .string(param.kind.rawValue),
                         "choices": plugin ? .null : param.choices.map(CLIOutput.strings) ?? .null,
                         "required": .bool(required.contains(param.key))])
            }), "untrusted": CLIOutput.untrusted(outside)
        ])
    }

    private static func validPluginKey(_ key: String) -> Bool {
        key.wholeMatch(of: /[A-Za-z0-9_.-]{1,64}/) != nil
    }

    private static func builtinName(_ id: String) -> String? {
        switch id {
        case "builtin.priority": "Priority"
        case "builtin.titleContains": "Title contains"
        case "builtin.titleRegex": "Title matches regex"
        case "builtin.messageContains": "Message contains"
        case "builtin.messageRegex": "Message matches regex"
        case "builtin.hasTag": "Has tag"
        case "builtin.hasClick": "Has click URL"
        case "builtin.hasAttachment": "Has attachment"
        case "builtin.isJSON": "Message is JSON"
        case "builtin.notify": "Show notification"
        case "builtin.popup": "Show popup"
        case "builtin.copy": "Copy to clipboard"
        case "builtin.runCommand": "Run command"
        case "builtin.openClick": "Open click URL"
        case "builtin.openURL": "Open URL"
        case "builtin.publish": "Publish message"
        case "builtin.runShortcut": "Run Shortcut"
        case "builtin.playSound": "Play sound"
        case "builtin.ignore": "Skip the topic's plan"
        default: nil
        }
    }

    private static func readRule(_ json: JSONValue, id: UUID, old: Rule?, state: CLIState, context: CLIContext,
                                 notes: inout [String]) throws -> Rule {
        let redactor = state.redactor()
        if let old, json == redactor.value(ruleRow(old, details: true, state: state)) { return old }
        let bad = CLIProblem("invalid", "Use a rule object as shown by ntfybar rules show --json.")
        guard let fields = json.object, Set(fields.keys).isSubset(of: [
            "id", "name", "enabled", "topicIds", "matchMode", "conditions", "actions", "skipTopicDefaults", "class", "why"
        ]), let name = fields["name"]?.rawString, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              CLIOutput.clean(name) == name else { throw bad }
        let topics = try (fields["topicIds"] ?? .array([])).array.map { entries in
            try entries.map { entry in
                guard let id = entry.rawString.flatMap(UUID.init(uuidString:)), state.config.topic(id) != nil, id != Rule.noTopic else {
                    throw CLIProblem("invalid", "The rule refers to an unknown topic id. See: ntfybar topics list")
                }
                return id
            }
        }
        guard let topics, Set(topics).count == topics.count,
              let mode = (fields["matchMode"] ?? .string("all")).rawString.flatMap(Rule.MatchMode.init(rawValue:)),
              case let .bool(enabled) = fields["enabled"] ?? .bool(true),
              case let .bool(skip) = fields["skipTopicDefaults"] ?? .bool(false),
              let conditions = (fields["conditions"] ?? .array([])).array,
              let actions = (fields["actions"] ?? .array([])).array else { throw bad }
        guard conditions.count + actions.count <= max(20, (old?.conditions.count ?? 0) + (old?.actions.count ?? 0)) else {
            throw CLIProblem("invalid", "Use at most 20 steps per rule.")
        }
        var inputIDs: Set<UUID> = [], finalIDs: Set<UUID> = []
        func readSteps(_ values: [JSONValue], oldSteps: [RuleStep]) throws -> [RuleStep] {
            try values.map { value in
                let step = try readStep(value, old: oldSteps, replace: old != nil, context: context, inputIDs: &inputIDs)
                guard finalIDs.insert(step.id).inserted else { throw CLIProblem("invalid", "A step id appears more than once.") }
                return step
            }
        }
        let when = try readSteps(conditions, oldSteps: old?.conditions ?? [])
        let then = try readSteps(actions, oldSteps: old?.actions ?? [])
        let storedName = old.flatMap { redactor.text($0.name) == name ? $0.name : nil } ?? name
        guard storedName == old?.name || storedName.count <= 200 else {
            throw CLIProblem("invalid", "Use at most 200 characters for the rule name.")
        }
        var rule = Rule(id: id, name: storedName, topicIds: topics, matchMode: mode, conditions: when,
                        actions: then, skipTopicDefaults: skip, enabled: enabled)
        if rule == old { return rule }
        let text = ruleText(rule)
        if text != old.map(ruleText), text.reduce(0, { $0 + $1.count }) > 4_000 {
            throw CLIProblem("invalid", "Use at most 4,000 characters for the rule name and text parameters.")
        }
        let classification = ruleClass(rule)
        let userRule = classification.kind == .user || old.map { ruleClass($0).kind == .user } == true
        let guardedAdd = old == nil && classification.kind == .protected && !state.config.commands.allowProtected
        if userRule || guardedAdd {
            if rule.enabled || old?.enabled == true {
                let reason = classification.why.first ?? old.flatMap { ruleClass($0).why.first } ?? "has a user step"
                notes.append("Saved switched off: it \(reason). The user can switch it on in Settings › Rules.")
            }
            rule.enabled = false
        }
        try validateSteps(when, kind: .condition, old: old?.conditions ?? [], enabled: rule.enabled, state: state)
        try validateSteps(then, kind: .action, old: old?.actions ?? [], enabled: rule.enabled, state: state)
        if when.isEmpty { notes.append("It has no condition, so it never runs.") }
        if topics.isEmpty { notes.append("This rule applies to every topic.") }
        return rule
    }

    private static func ruleText(_ rule: Rule) -> [String] {
        [rule.name] + (rule.conditions + rule.actions).flatMap { step in
            step.params.keys.sorted().compactMap { step.params[$0]?.rawString }
        }
    }

    private static func readStep(_ json: JSONValue, old: [RuleStep], replace: Bool, context: CLIContext,
                                 inputIDs: inout Set<UUID>) throws -> RuleStep {
        let bad = CLIProblem("invalid", "Each step needs a provider id and parameter object.")
        guard let fields = json.object, Set(fields.keys).isSubset(of: ["id", "providerId", "params", "hidden"]),
              let provider = fields["providerId"]?.rawString, !provider.isEmpty,
              var params = (fields["params"] ?? .object([:])).object,
              let hidden = (fields["hidden"] ?? .array([])).array else { throw bad }
        let supplied = try fields["id"].map { value in
            guard let id = value.rawString.flatMap(UUID.init(uuidString:)), id != Rule.noTopic else { throw bad }
            guard inputIDs.insert(id).inserted else { throw CLIProblem("invalid", "A step id appears more than once.") }
            return id
        }
        let retained = replace ? supplied : nil
        let original = old.first { $0.id == retained && $0.providerId == provider }
        for item in hidden {
            guard let key = item.rawString, params[key] == nil, let preserved = original?.params[key] else {
                throw CLIProblem("invalid", "Hidden parameters need the same step id and provider in the rule being replaced.")
            }
            params[key] = preserved
        }
        for (key, value) in params where value != original?.params[key] {
            if let text = value.rawString, text.count > 2_000 {
                throw CLIProblem("invalid", "Use at most 2,000 characters for a rule step's text parameter.")
            }
        }
        let id = retained ?? context.newID()
        guard id != Rule.noTopic else { throw CLIProblem("failed", "Couldn't make a new step id.") }
        return RuleStep(id: id, provider, params)
    }

    private static func requiredKeys(_ provider: String) -> Set<String> {
        switch provider {
        case "builtin.titleContains", "builtin.messageContains": ["needle"]
        case "builtin.titleRegex", "builtin.messageRegex": ["pattern"]
        case "builtin.hasTag": ["tag"]
        case "builtin.runCommand": ["command"]
        case "builtin.openURL": ["template"]
        case "builtin.publish": ["topicId", "message"]
        case "builtin.runShortcut", "builtin.playSound": ["name"]
        default: []
        }
    }

    private static func validateSteps(_ steps: [RuleStep], kind: ProviderKind, old: [RuleStep], enabled: Bool,
                                      state: CLIState) throws {
        for step in steps {
            guard let descriptor = state.live?.steps.first(where: {
                $0.descriptor.id == step.providerId && $0.descriptor.kind == kind && $0.available
            }) else {
                if !enabled && old.contains(step) { continue }
                throw CLIProblem("invalid", "A rule step is unavailable. See: ntfybar rules steps")
            }
            var required = requiredKeys(step.providerId).union(descriptor.required)
            if step.providerId == "builtin.copy", step.params["what"] == .string("template") { required.insert("template") }
            if required.contains(where: { key in
                guard let value = step.params[key], value != .null else { return true }
                return value.rawString?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
            }) {
                throw CLIProblem("invalid", "A rule step is missing a required parameter. See: ntfybar rules steps")
            }
            for (key, value) in step.params {
                guard let parameter = descriptor.descriptor.params.first(where: { $0.key == key }),
                      validParam(value, kind: parameter.kind, choices: parameter.choices, state: state) else {
                    throw CLIProblem("invalid", "A rule step has an invalid parameter. See: ntfybar rules steps")
                }
            }
        }
    }

    private static func validParam(_ value: JSONValue, kind: ParamSpec.Kind, choices: [String]?, state: CLIState) -> Bool {
        switch kind {
        case .text: return value.rawString != nil
        case .number:
            if case let .number(n) = value { return Int(exactly: n) != nil }
            return false
        case .bool:
            if case .bool = value { return true }
            return false
        case .choice: return value.rawString.map { choices?.contains($0) == true } ?? false
        case .topic:
            return value.rawString.flatMap(UUID.init(uuidString:)).flatMap(state.config.topic) != nil
        }
    }

    static func plugins(_ command: Command, state: CLIState) throws -> Outcome {
        let packages = state.live?.plugins ?? []
        if command.subcommand == "list" {
            let rows: [JSONValue] = packages.map { package in
                let manifest = package.manifest
                let valid = PluginManifest.isValidId(package.id)
                let source: String = switch package.source {
                case .bundled: "bundled"
                case .installed: "installed"
                case .local: "local"
                }
                let status: String = switch package.state {
                case .active: "on"
                case .needsConsent: "needs-consent"
                case .disabled: "off"
                case .invalid: "broken"
                }
                let asked = (manifest?.permissions ?? []).filter { Permission(rawValue: $0) != nil }
                let grant = state.config.plugins.grants[package.id]
                let allowed = grant?.source == package.source.key ? Set(grant?.permissions ?? []).intersection(asked).sorted() : []
                var outside: [String: JSONValue] = [
                    "name": manifest.map { .string($0.name) } ?? .null,
                    "description": manifest.map { .string($0.description) } ?? .null,
                    "errors": CLIOutput.strings(package.errors)
                ]
                if !valid { outside["id"] = .string(package.id) }
                let version = manifest?.version
                let validVersion = package.state != .invalid && version?.wholeMatch(of: /[0-9A-Za-z.+-]{1,30}/) != nil
                if !validVersion, let version { outside["version"] = .string(version) }
                return .object([
                    "id": valid ? .string(package.id) : .null,
                    "version": validVersion ? version.map(JSONValue.string) ?? .null : .null,
                    "state": .string(status), "source": .string(source),
                    "permissions": .object(["asked": CLIOutput.strings(asked), "allowed": CLIOutput.strings(allowed)]),
                    "untrusted": CLIOutput.untrusted(outside)
                ])
            }
            return answer(.array(rows), command, state)
        }
        let id = asciiLower(command.operands[0])
        guard PluginManifest.isValidId(id), let package = packages.first(where: { $0.id == id && $0.state != .invalid }),
              let manifest = package.manifest else {
            throw CLIProblem("unknown", "No usable plugin with that id. See: ntfybar plugins list")
        }
        let enable = command.subcommand == "on"
        if enable && !consented(package, manifest: manifest, config: state.config) {
            throw CLIProblem("protected", "Allow this plugin in Settings › Plugins before turning it on.")
        }
        var config = state.config
        let old = !config.plugins.disabledIds.contains(id)
        if enable { config.plugins.disabledIds.removeAll { $0 == id } }
        else if old { config.plugins.disabledIds.append(id) }
        return try change(command, state, config: config, changes: [.init("plugins.\(id).enabled", .bool(old), .bool(enable))])
    }
}

import Foundation

extension CLI {
    public static func finishSystem(key: String, requested: JSONValue, reported: JSONValue, answer: CLIAnswer,
                                    command: Command, state: CLIState) -> CLIAnswer {
        guard requested != reported else { return answer }
        let failure = CLIOutput.error(CLIProblem("failed", "The system didn't change this setting."),
                                      json: command.json, redactor: state.redactor())
        var result = CLIOutput.done(.object(["system." + key: reported]), json: command.json,
                                    redactor: state.redactor(), exit: failure.exit)
        result.err = failure.err
        return result
    }

    static func settings(_ command: Command, input: String?, state: CLIState, context: CLIContext) throws -> Outcome {
        let stored = CLICatalog.settings
        let catalog = stored + CLICatalog.system(state)
        let args = command.operands
        switch command.subcommand {
        case "list":
            let values = settingValues(catalog, root: state.config)
            let groups = [
                ("General", ["bellOpens", "groupRows", "downloadDir"]), ("Popup styles", ["alertStyles"]),
                ("Quiet hours", ["quietHours"]), ("Publishing", ["publish"]), ("System", ["system"]),
                ("Command line", ["commands"])
            ]
            return answer(values, command, state) { safe in
                groups.compactMap { title, prefixes -> String? in
                    let keys = catalog.filter { key in prefixes.contains { key.key == $0 || key.key.hasPrefix($0 + ".") } }
                    guard !keys.isEmpty else { return nil }
                    return ([title] + keys.map { key in
                        let value = key.read(state.config)
                        let mark = value != .null && value != key.defaultValue(context) ? " *" : ""
                        return "\(key.key) = \(CLIOutput.inline(safe[key.key] ?? .null))\(mark)"
                    }).joined(separator: "\n")
                }.joined(separator: "\n\n")
            }
        case "describe":
            let selected = try args.first.map { [try setting($0, in: catalog)] } ?? catalog
            return answer(describe(selected, root: state.config, state: state, context: context), command, state)
        case "get":
            let key = try setting(args[0], in: catalog)
            let value = key.read(state.config)
            return answer(.object([key.key: value]), command, state) { CLIOutput.text($0[key.key] ?? .null) }
        case "path":
            let path = state.directory?.path
            return answer(.object(["path": path.map(JSONValue.string) ?? .null]), command, state) { CLIOutput.inline($0["path"] ?? .null) }
        case "export":
            let redactor = state.redactor()
            var notes: [String] = []
            func exportValues<Root>(_ keys: [CLIKey<Root>], root: Root, prefix: String = "") -> JSONValue {
                var values: [String: JSONValue] = [:]
                for key in keys {
                    let value = key.read(root)
                    if !key.type.hasStructuredValue, redactor.changesParam(value) { notes.append("Skipped \(prefix)\(key.key) because its value is private.") }
                    else { values[key.key] = value }
                }
                return .object(values)
            }
            let general = exportValues(stored.filter { $0.write != nil }, root: state.config)
            let topics = state.config.topics.map { topic in
                JSONValue.object(["id": .string(topic.id.uuidString),
                    "settings": exportValues(CLICatalog.topics.filter { $0.key != "label" }, root: topic,
                                             prefix: "topics.\(topic.id.uuidString).")])
            }
            var fields: [String: JSONValue] = ["format": .string("ntfybar-settings"), "version": .number(1),
                                               "settings": general, "topics": .array(topics)]
            if !notes.isEmpty { fields["notes"] = CLIOutput.strings(notes) }
            let document = JSONValue.object(fields)
            return .answer(CLIOutput.done(document, json: true, redactor: .init()))
        case "import":
            return try importSettings(command, input: input, state: state, context: context)
        case "set", "reset":
            let edits: [(CLIKey<Config>, JSONValue)]
            if command.subcommand == "set" {
                edits = try editsFromArgs(args, catalog: catalog)
            } else {
                let keys = command.options["all"] != nil ? stored.filter { $0.write != nil } : try args.map { try setting($0, in: catalog) }
                edits = keys.map { ($0, $0.defaultValue(context)) }
            }
            try rejectRepeated(edits.map { $0.0.key })
            if let edit = edits.first(where: { $0.0.key.hasPrefix("system.") }) {
                guard edits.count == 1 else { throw CLIProblem("invalid", "Change one system setting at a time.") }
                let key = edit.0
                let value = try key.checked(edit.1, state: state, context: context)
                return try change(command, state, host: .system(key: String(key.key.dropFirst(7)), value: value),
                                  changes: [.init(key.key, key.read(state.config), value)])
            }
            var config = state.config
            let changes = try apply(edits, root: &config, state: state, context: context)
            return try change(command, state, config: config, changes: changes)
        default: throw CLIProblem("usage", "See ntfybar settings --help.", exit: 2)
        }
    }

    static func setting<Root>(_ key: String, in catalog: [CLIKey<Root>], topic: Bool = false) throws -> CLIKey<Root> {
        let lower = asciiLower(key)
        if let match = catalog.first(where: { asciiLower($0.key) == lower }) { return match }
        let full = topic ? "topic." + lower : lower
        if let entry = CLICatalog.notHere.first(where: { asciiLower($0.key) == full }),
           entry.value.hasPrefix("Settings ›") {
            throw CLIProblem("protected", "Change this in \(entry.value).")
        }
        let nearest = catalog.map(\.key).min {
            let a = spellingDistance(lower, asciiLower($0)), b = spellingDistance(lower, asciiLower($1))
            return a == b ? $0 < $1 : a < b
        }
        throw CLIProblem("unknown", nearest.map { "Unknown setting. Did you mean \($0)?" } ?? "Unknown setting.")
    }

    private static func spellingDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a.utf8.prefix(128)), b = Array(b.utf8)
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var next = [i + 1]
            for (j, y) in b.enumerated() { next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (x == y ? 0 : 1))) }
            row = next
        }
        return row.last ?? a.count
    }

    static func settingValues<Root>(_ catalog: [CLIKey<Root>], root: Root) -> JSONValue {
        .object(Dictionary(uniqueKeysWithValues: catalog.map { ($0.key, $0.read(root)) }))
    }

    static func describe<Root>(_ catalog: [CLIKey<Root>], root: Root?, state: CLIState, context: CLIContext) -> JSONValue {
        .object(Dictionary(uniqueKeysWithValues: catalog.map { key in
            (key.key, key.describe(value: root.map(key.read) ?? key.defaultValue(context), state: state, context: context))
        }))
    }

    static func editsFromArgs<Root>(_ args: [String], catalog: [CLIKey<Root>]) throws -> [(CLIKey<Root>, JSONValue)] {
        try stride(from: 0, to: args.count, by: 2).map { i in
            let key = try setting(args[i], in: catalog, topic: Root.self == TopicConfig.self)
            return (key, JSONValue.parse(args[i + 1]) ?? .string(args[i + 1]))
        }
    }

    static func apply<Root>(_ edits: [(CLIKey<Root>, JSONValue)], root: inout Root, state: CLIState,
                            context: CLIContext, prefix: String = "") throws -> [Change] {
        try rejectRepeated(edits.map { $0.0.key })
        return try edits.map { key, value in
            guard let write = key.write else { throw CLIProblem("protected", "Change \(key.key) in Settings › General.") }
            let old = key.read(root)
            write(&root, try key.checked(value, state: state, context: context), context)
            let new = key.read(root)
            if new != old, let text = new.rawString, text.count > 200 {
                switch key.key {
                case "label": throw CLIProblem("invalid", "Use at most 200 characters for the topic label.")
                case "publish.title": throw CLIProblem("invalid", "Use at most 200 characters for the publish title.")
                default: break
                }
            }
            return Change(prefix + key.key, old, new)
        }
    }

    static func rejectRepeated(_ keys: [String]) throws {
        if Set(keys).count != keys.count { throw CLIProblem("invalid", "A setting or topic appears more than once.") }
    }

    private static func importSettings(_ command: Command, input: String?, state: CLIState, context: CLIContext) throws -> Outcome {
        let payload = try readJSON(input)
        let bad = CLIProblem("invalid", "Use an ntfybar-settings file with version 1.")
        guard let fields = payload.object, Set(fields.keys).isSubset(of: ["format", "version", "settings", "topics", "notes"]),
              fields["format"] == .string("ntfybar-settings"), fields["version"] == .number(1) else { throw bad }
        if let notes = fields["notes"], notes.array?.allSatisfy({ $0.rawString != nil }) != true { throw bad }
        let settings: [String: JSONValue] = try fields["settings"].map { value in
            guard let object = value.object else { throw bad }
            return object
        } ?? [:]
        let topics: [JSONValue] = try fields["topics"].map { value in
            guard let entries = value.array else { throw bad }
            return entries
        } ?? []
        var config = state.config
        var changes = try apply(settings.keys.sorted().map { key in
            (try setting(key, in: CLICatalog.settings), settings[key] ?? .null)
        }, root: &config, state: state, context: context)
        var seen: Set<UUID> = []
        var notes: [String] = []
        for entry in topics {
            guard let fields = entry.object, Set(fields.keys) == ["id", "settings"],
                  let id = fields["id"]?.rawString.flatMap(UUID.init(uuidString:)), let values = fields["settings"]?.object else { throw bad }
            guard seen.insert(id).inserted else { throw CLIProblem("invalid", "A topic appears more than once.") }
            let keys = CLICatalog.topics.filter { $0.key != "label" }
            let edits = try values.keys.sorted().map { (try setting($0, in: keys, topic: true), values[$0] ?? .null) }
            try rejectRepeated(edits.map { $0.0.key })
            guard let index = config.topics.firstIndex(where: { $0.id == id }) else {
                notes.append("Skipped missing topic \(id.uuidString).")
                continue
            }
            try cleanEdit(id, "topic", state)
            changes += try apply(edits, root: &config.topics[index], state: state, context: context,
                                 prefix: "topics.\(id.uuidString).")
        }
        return try change(command, state, config: config, changes: changes, notes: notes,
                          dryRun: command.options["dry-run"] != nil)
    }
}

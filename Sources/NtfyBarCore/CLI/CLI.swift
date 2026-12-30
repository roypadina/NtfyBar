import Foundation

extension CLI {
    public static func run(_ command: Command, input: String?, state: CLIState, context: CLIContext) -> Outcome {
        do {
            if command.needsApp && state.live == nil {
                throw CLIProblem("not-running", "NtfyBar is not running. Open it and try again.", exit: 3)
            }
            if command.verb == "topics", command.subcommand == "add", command.options["name-stdin"] != nil,
               !state.config.commands.allowProtected {
                throw CLIProblem("protected", "topic name is protected. The user can allow this in Settings › General › Let commands change protected settings.")
            }
            if let input, input.utf8.count > 2_000_000 { throw CLIProblem("failed", "The input is too large") }
            if command.needsInput != nil && input == nil { throw CLIProblem("invalid", "Input is required.") }
            switch command.verb {
            case "--version":
                return .answer(versionAnswer(state.version, json: command.json))
            case "status": return answer(status(state, context: context), command, state)
            case "settings": return try settings(command, input: input, state: state, context: context)
            case "topics": return try topics(command, input: input, state: state, context: context)
            case "servers": return try servers(command, input: input, state: state, context: context)
            case "rules": return try rules(command, input: input, state: state, context: context)
            case "plugins": return try plugins(command, state: state)
            case "messages": return try messages(command, state: state, context: context)
            case "send", "compose", "--send": return try send(command, input: input, state: state)
            case "pause", "resume":
                var config = state.config
                config.pausedUntil = command.verb == "resume" ? nil : try deadline(command, context: context)
                return try change(command, state, config: config, changes: [
                    .init("pausedUntil", pauseValue(state.config.pausedUntil), pauseValue(config.pausedUntil))
                ])
            default: throw CLIProblem("usage", "See ntfybar --help.", exit: 2)
            }
        } catch let problem as CLIProblem {
            return .answer(CLIOutput.error(problem, json: command.json, redactor: state.redactor()))
        } catch {
            return .answer(CLIOutput.error(CLIProblem("failed", "The command failed."), json: command.json, redactor: state.redactor()))
        }
    }

    struct Change {
        let key: String
        let old: JSONValue
        let new: JSONValue

        init(_ key: String, _ old: JSONValue, _ new: JSONValue) {
            self.key = key
            self.old = old
            self.new = new
        }

        var json: JSONValue { .object(["key": .string(key), "old": old, "new": new]) }
    }

    static func change(_ command: Command, _ state: CLIState, config: Config? = nil, rules: [Rule]? = nil,
                       host: CLIHostChange = .none, changes: [Change], notes: [String] = [],
                       dryRun: Bool = false) throws -> Outcome {
        let nextConfig = config ?? state.config, nextRules = rules ?? state.rules
        let changes = changes.filter { $0.old != $0.new }
        var notes = notes
        switch protection(before: state, config: nextConfig, rules: nextRules, host: host) {
        case .free: break
        case let .userOnly(reasons):
            throw CLIProblem("protected", reasons.joined(separator: " "))
        case let .protected(reasons):
            let messages = reasons.map { "\($0) is protected. The user can allow this in Settings › General › Let commands change protected settings." }
            if dryRun { notes += messages }
            else if !state.config.commands.allowProtected { throw CLIProblem("protected", messages.joined(separator: " ")) }
        }
        if !dryRun && nextConfig != state.config && !state.unreadableSignIns.isEmpty {
            throw CLIProblem("failed", "A sign-in can't be read. Check Settings › Servers.")
        }
        let payload: JSONValue = .object(["changes": .array(changes.map(\.json)), "notes": CLIOutput.strings(notes)])
        let answer = CLIOutput.done(payload, json: command.json, redactor: state.redactor(config: nextConfig)) { safe in
            let lines = (safe["changes"]?.array ?? []).compactMap { row -> String? in
                guard let key = row["key"]?.rawString, let old = row["old"], let new = row["new"] else { return nil }
                return "\(key): \(CLIOutput.inline(old)) → \(CLIOutput.inline(new))"
            }
            let notes = (safe["notes"]?.array ?? []).map { "Note: " + CLIOutput.inline($0) }
            return ((lines.isEmpty ? ["no changes"] : lines) + notes).joined(separator: "\n")
        }
        guard answer.exit == 0, !dryRun else { return .answer(answer) }
        if nextConfig != state.config { return .saveConfig(nextConfig, answer) }
        if nextRules != state.rules { return .saveRules(nextRules, answer) }
        if case let .system(key, value) = host, state.live?.system[key] != value {
            return .system(key: key, value: value, answer)
        }
        return .answer(answer)
    }

    static func answer(_ value: JSONValue, _ command: Command, _ state: CLIState,
                       forceJSON: Bool = false, text: ((JSONValue) -> String)? = nil) -> Outcome {
        .answer(CLIOutput.done(value, json: forceJSON || command.json,
                               redactor: state.redactor(), text: text))
    }

    static func topic(_ token: String, _ state: CLIState) throws -> TopicConfig {
        let names = Set(state.config.topics.map { asciiLower($0.topic) })
        return try resolve(token, in: state.config.topics, id: \.id,
                           name: { names.contains(asciiLower($0.label)) ? "" : $0.label },
                           missing: "No topic with that id or label. See: ntfybar topics list", kind: "topic")
    }

    static func server(_ token: String, _ state: CLIState) throws -> ServerConfig {
        try resolve(token, in: state.config.servers, id: \.id, name: { $0.baseURL?.absoluteString ?? "" },
                    missing: "No server with that id or address. See: ntfybar servers list", kind: "server")
    }

    static func rule(_ token: String, _ state: CLIState) throws -> Rule {
        try resolve(token, in: state.rules, id: \.id, name: \.name,
                    missing: "No rule with that id or name. See: ntfybar rules list", kind: "rule")
    }

    private static func resolve<T>(_ token: String, in values: [T], id: (T) -> UUID, name: (T) -> String,
                                   missing: String, kind: String) throws -> T {
        let token = asciiLower(token)
        guard !token.isEmpty else { throw CLIProblem("unknown", missing) }
        if let full = UUID(uuidString: token), let match = values.first(where: { id($0) == full }) { return match }
        let matches = values.filter {
            (token.utf8.count >= 4 && asciiLower(id($0).uuidString).hasPrefix(token)) || asciiLower(name($0)) == token
        }
        guard let match = matches.first else { throw CLIProblem("unknown", missing) }
        guard matches.count == 1 else {
            throw CLIProblem("ambiguous", "More than one \(kind) matches. Use an id: "
                             + matches.map { id($0).uuidString }.joined(separator: ", "))
        }
        return match
    }

    static func cleanEdit(_ id: UUID, _ type: String, _ state: CLIState) throws {
        let ids: Set<UUID>? = switch type {
        case "topic": state.live?.dirtyTopics
        case "server": state.live?.dirtyServers
        default: state.live?.dirtyRules
        }
        if ids?.contains(id) == true {
            throw CLIProblem("busy", "Settings has an unsaved edit of this \(type). Save or discard it first.")
        }
    }

    static func pauseValue(_ date: Date?) -> JSONValue {
        date == .distantFuture ? .string("indefinite") : CLIOutput.date(date)
    }

    static func isClockTime(_ string: String) -> Bool {
        let bytes = Array(string.utf8)
        return bytes.count == 5 && bytes[2] == 58
            && [bytes[0], bytes[1], bytes[3], bytes[4]].allSatisfy { (48...57).contains($0) }
            && QuietHours.isValidTime(string)
    }

    static func duration(_ string: String) -> TimeInterval? {
        guard let unit = string.last, let n = Int(string.dropLast()), n > 0 else { return nil }
        let factor: Int = switch unit {
        case "m": 60
        case "h": 3600
        case "d": 86400
        default: 0
        }
        guard factor > 0, n <= 365 * 86400 / factor else { return nil }
        return TimeInterval(n * factor)
    }

    static func time(_ string: String, context: CLIContext, previous: Bool = false) -> Date? {
        if isClockTime(string), let minutes = QuietHours.minutes(string) {
            return context.calendar.nextDate(after: context.now,
                                             matching: DateComponents(hour: minutes / 60, minute: minutes % 60, second: 0),
                                             matchingPolicy: .nextTime,
                                             direction: previous ? .backward : .forward)
        }
        guard string.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?(?:Z|[+-][0-9]{2}:?[0-9]{2})/) != nil else {
            return nil
        }
        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: string) { return date }
        iso.formatOptions.insert(.withFractionalSeconds)
        return iso.date(from: string)
    }

    static func deadline(_ command: Command, context: CLIContext) throws -> Date {
        if let raw = command.options["for"] {
            guard let interval = duration(raw) else { throw CLIProblem("invalid", "Use a duration such as 15m, 2h or 3d, up to 365d.") }
            return context.now.addingTimeInterval(interval)
        }
        if let raw = command.options["until"] {
            guard let date = time(raw, context: context), date > context.now else {
                throw CLIProblem("invalid", "Use a future time in HH:MM or ISO 8601 with a time zone.")
            }
            return date
        }
        return .distantFuture
    }

    static func readJSON(_ input: String?) throws -> JSONValue {
        guard let input else { throw CLIProblem("invalid", "Input is required.") }
        var scan = CLIJSONKeys(input)
        guard scan.valid(), let value = JSONValue.parse(input) else {
            throw CLIProblem("invalid", "Use valid JSON with no repeated keys.")
        }
        return value
    }
}

/// Foundation accepts duplicate object keys. Reject them before decoding a file.
private struct CLIJSONKeys {
    let bytes: [UInt8]
    var index = 0

    init(_ source: String) { bytes = Array(source.utf8) }

    var current: UInt8? { index < bytes.count ? bytes[index] : nil }

    mutating func spaces() {
        while let byte = current, [9, 10, 13, 32].contains(byte) { index += 1 }
    }

    mutating func take(_ byte: UInt8) -> Bool {
        spaces()
        guard current == byte else { return false }
        index += 1
        return true
    }

    mutating func stringEnd() -> Bool {
        while let next = current {
            index += 1
            if next == 34 { return true }
            if next == 92 { index += 1 }
        }
        return false
    }

    mutating func valid(_ depth: Int = 0) -> Bool {
        guard depth < 128 else { return false }
        spaces()
        if take(123) {
            if take(125) { return true }
            var keys: Set<String> = []
            repeat {
                guard take(34) else { return false }
                let start = index - 1
                guard stringEnd(),
                      let key = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<index])),
                      keys.insert(key).inserted, take(58), valid(depth + 1) else { return false }
            } while take(44)
            return take(125)
        }
        if take(91) {
            if take(93) { return true }
            repeat {
                guard valid(depth + 1) else { return false }
            } while take(44)
            return take(93)
        }
        if take(34) { return stringEnd() }
        let start = index
        while let next = current, ![9, 10, 13, 32, 44, 93, 125].contains(next) { index += 1 }
        return start != index
    }
}

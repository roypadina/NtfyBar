import Foundation

extension CLI {
    static func status(_ state: CLIState, context: CLIContext) -> JSONValue {
        let config = state.config
        let active = config.topics.filter { $0.enabled && TopicConfig.isValidTopicName($0.topic) }
        let paused = config.isPaused(at: context.now)
        let connection = state.live.map { live in
            let states = active.compactMap { live.streams[$0.serverId] }
            if active.isEmpty { return "no-topics" }
            if states.contains(where: { if case .authFailed = $0 { true } else { false } }) { return "sign-in-refused" }
            if states.contains(where: { if case .redirected = $0 { true } else { false } }) { return "redirected" }
            if states.contains(where: { if case .reconnecting = $0 { true } else { false } }) { return "reconnecting" }
            if states.count == active.count && states.allSatisfy({ $0 == .connected }) { return "connected" }
            return "connecting"
        }
        return .object([
            "running": .bool(state.live != nil), "version": .string(state.version),
            "connection": connection.map(JSONValue.string) ?? .null,
            "servers": .array(config.servers.map { server in
                .object(["id": .string(server.id.uuidString), "address": address(server),
                         "state": stream(state.live?.streams[server.id])])
            }),
            "topics": .object([
                "total": CLIOutput.number(config.topics.count), "on": CLIOutput.number(config.topics.filter(\.enabled).count),
                "muted": CLIOutput.number(config.topics.filter { $0.isMuted(at: context.now) }.count)
            ]),
            "unread": state.live.map { live in
                .number(config.topics.reduce(0.0) { $0 + Double(live.topics[$1.id]?.unread ?? 0) })
            } ?? .null,
            "paused": .bool(paused), "pausedUntil": CLIOutput.date(paused ? config.pausedUntil : nil),
            "quietNow": .bool(config.quietHours.enabled && config.quietHours.contains(context.now, calendar: context.calendar)),
            "allowProtected": .bool(config.commands.allowProtected),
            "savedAt": CLIOutput.date(state.live == nil ? state.savedAt : nil)
        ])
    }

    private static func stream(_ state: NtfyStream.State?) -> JSONValue {
        switch state {
        case .connecting: .string("connecting")
        case .connected: .string("connected")
        case .reconnecting: .string("reconnecting")
        case .authFailed: .string("sign-in-refused")
        case .redirected: .string("redirected")
        case .stopped: .string("stopped")
        case nil: .null
        }
    }

    private static func address(_ server: ServerConfig) -> JSONValue {
        // Invalid hand-edited URLs can contain user info, queries or fragments.
        server.baseURL.map { .string($0.absoluteString) } ?? .null
    }

    private static func topicRow(_ topic: TopicConfig, state: CLIState, context: CLIContext, details: Bool = false) -> JSONValue {
        let muted = topic.isMuted(at: context.now)
        var row: [String: JSONValue] = [
            "id": .string(topic.id.uuidString), "label": .string(topic.label), "name": .string(CLIOutput.shortName(topic.topic)),
            "server": .string(topic.serverId.uuidString), "enabled": .bool(topic.enabled), "muted": .bool(muted),
            "mutedUntil": CLIOutput.date(muted ? topic.mutedUntil : nil),
            "unread": state.live.map { CLIOutput.number($0.topics[topic.id]?.unread ?? 0) } ?? .null,
            "state": topic.enabled ? stream(state.live?.streams[topic.serverId]) : .null,
            "commandsMayRead": .bool(state.config.commandsMayRead(topic)), "commandsMaySend": .bool(state.config.commandsMaySend(topic))
        ]
        if details {
            row["settings"] = settingValues(CLICatalog.topics, root: topic)
            row["command"] = .object(["set": .bool(topic.command != nil)])
            row["latestCommand"] = .object(["set": .bool(topic.runLatestCommand?.isEmpty == false)])
            row["card"] = .object(["set": .bool(topic.popup.card != nil)])
        }
        return .object(row)
    }

    static func topics(_ command: Command, input: String?, state: CLIState, context: CLIContext) throws -> Outcome {
        let args = command.operands
        let catalog = CLICatalog.topics
        switch command.subcommand {
        case "list":
            return answer(.array(state.config.topics.map { topicRow($0, state: state, context: context) }), command, state)
        case "show":
            return answer(topicRow(try topic(args[0], state), state: state, context: context, details: true), command, state)
        case "describe":
            let entries = try args.first.map { [try setting($0, in: catalog, topic: true)] } ?? catalog
            return answer(describe(entries, root: nil, state: state, context: context), command, state)
        case "add":
            return try addTopic(command, input: input, state: state, context: context)
        case "set", "reset", "mute", "unmute":
            let old = try topic(args[0], state)
            try cleanEdit(old.id, "topic", state)
            guard let index = state.config.topics.firstIndex(where: { $0.id == old.id }) else {
                throw CLIProblem("unknown", "No topic with that id or label. See: ntfybar topics list")
            }
            var config = state.config
            var updated = old
            let changes: [Change]
            if command.subcommand == "mute" || command.subcommand == "unmute" {
                updated.mutedUntil = command.subcommand == "unmute" ? nil : try deadline(command, context: context)
                changes = [.init("mutedUntil", pauseValue(old.mutedUntil), pauseValue(updated.mutedUntil))]
            } else {
                let values = Array(args.dropFirst())
                let isSet = command.subcommand == "set"
                let strideSize = isSet ? 2 : 1
                let edits: [(CLIKey<TopicConfig>, JSONValue)] = try stride(from: 0, to: values.count, by: strideSize).flatMap { i in
                    let name = asciiLower(values[i])
                    let keys: [CLIKey<TopicConfig>]
                    if name.hasPrefix("alerts.all.") {
                        keys = try TopicConfig.priorities.map { priority in
                            try setting("alerts.\(priority)." + name.dropFirst("alerts.all.".count), in: catalog, topic: true)
                        }
                    } else {
                        keys = [try setting(values[i], in: catalog, topic: true)]
                    }
                    return keys.map { key in
                        (key, isSet ? JSONValue.parse(values[i + 1]) ?? .string(values[i + 1]) : key.defaultValue(context))
                    }
                }
                changes = try apply(edits, root: &updated, state: state, context: context)
            }
            config.topics[index] = updated
            return try change(command, state, config: config, changes: changes)
        default: throw CLIProblem("usage", "See ntfybar topics --help.", exit: 2)
        }
    }

    private static func addTopic(_ command: Command, input: String?, state: CLIState, context: CLIContext) throws -> Outcome {
        let label = command.options["label"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !label.isEmpty, CLIOutput.clean(label) == label else { throw CLIProblem("invalid", "Give the topic a label.") }
        guard label.count <= 200 else { throw CLIProblem("invalid", "Use at most 200 characters for the topic label.") }
        let server: ServerConfig
        if let selected = command.options["server"] {
            server = try self.server(selected, state)
        } else if state.config.servers.count == 1, let only = state.config.servers.first {
            server = only
        } else {
            throw CLIProblem("invalid", "Choose a server with --server. See: ntfybar servers list")
        }
        try cleanEdit(server.id, "server", state)
        guard server.baseURL != nil else { throw CLIProblem("invalid", "Check the address in Settings › Servers.") }
        let supplied = input?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = supplied ?? context.randomTopicName()
        guard TopicConfig.isValidTopicName(name),
              !state.config.topics.contains(where: { $0.serverId == server.id && $0.topic == name }) else {
            throw CLIProblem("invalid", "Use a valid topic name that is new on this server.")
        }
        let id = context.newID()
        guard id != Rule.noTopic, state.config.topic(id) == nil else { throw CLIProblem("failed", "Couldn't make a new topic id.") }
        let topic = TopicConfig(id: id, serverId: server.id, topic: name, label: label)
        var config = state.config
        config.topics.append(topic)
        return try change(command, state, config: config, host: supplied == nil ? .generatedTopic(id: id, name: name) : .none,
                          changes: [.init("topics.\(id.uuidString)", .null, .object([
                              "id": .string(id.uuidString), "name": .string(CLIOutput.shortName(name))
                          ]))])
    }

    static func servers(_ command: Command, input: String?, state: CLIState, context: CLIContext) throws -> Outcome {
        let args = command.operands
        switch command.subcommand {
        case "list":
            let rows = state.config.servers.map { server -> JSONValue in
                let unreadable = state.unreadableSignIns.contains(server.id)
                return .object([
                    "id": .string(server.id.uuidString), "address": address(server),
                    "signIn": signIn(server.auth, unreadable: unreadable),
                    "needsSignIn": .bool(unreadable || server.needsSignIn),
                    "topics": CLIOutput.number(state.config.topics.filter { $0.serverId == server.id }.count),
                    "state": stream(state.live?.streams[server.id])
                ])
            }
            return answer(.array(rows), command, state)
        case "test":
            let server = try server(args[0], state)
            guard !state.unreadableSignIns.contains(server.id) else {
                throw CLIProblem("failed", "The sign-in can't be read. Check Settings › Servers.")
            }
            return .work(.test(server))
        case "add", "login":
            var config = state.config
            if command.subcommand == "add" {
                let auth = try credentials(command, input: input)
                guard CLIOutput.clean(args[0]) == args[0], let address = ServerConfig.validatedURL(args[0]) else {
                    throw CLIProblem("invalid", "Enter an http(s) address without a username, query or fragment.")
                }
                guard !config.servers.contains(where: { $0.baseURL?.absoluteString == address.absoluteString }) else {
                    throw CLIProblem("invalid", "That server is already in Settings › Servers.")
                }
                let id = context.newID()
                guard id != Rule.noTopic, config.server(id) == nil else { throw CLIProblem("failed", "Couldn't make a new server id.") }
                let server = ServerConfig(id: id, url: address.absoluteString, auth: auth)
                config.servers.append(server)
                return try change(command, state, config: config, changes: [.init("servers.\(id.uuidString)", .null, .object([
                    "id": .string(id.uuidString), "address": .string(address.absoluteString), "signIn": signIn(auth)
                ]))])
            }
            let old = try server(args[0], state)
            try cleanEdit(old.id, "server", state)
            guard let index = config.servers.firstIndex(where: { $0.id == old.id }), old.baseURL != nil else {
                throw CLIProblem("invalid", "Check the address in Settings › Servers.")
            }
            if !config.commands.allowProtected, old.auth != .none || state.unreadableSignIns.contains(old.id) {
                throw CLIProblem("protected", "sign-in is protected. The user can allow this in Settings › General › Let commands change protected settings.")
            }
            let auth = try credentials(command, input: input)
            config.servers[index].auth = auth
            let changed = old.auth != auth || old.loginFor != config.servers[index].loginFor
            let notes = changed ? ["Sign-in saved."] : []
            let replacement = old.auth != .none && changed
            let signInChange: Change = replacement ? .init("signIn", .string("set"), .string("replaced"))
                : .init("signIn", signIn(old.auth), signIn(auth))
            return try change(command, state, config: config, changes: [signInChange], notes: notes)
        default: throw CLIProblem("usage", "See ntfybar servers --help.", exit: 2)
        }
    }

    private static func signIn(_ auth: ServerAuth, unreadable: Bool = false) -> JSONValue {
        if unreadable { return .object(["set": .null, "kind": .null]) }
        let kind: JSONValue = switch auth {
        case .none: .null
        case .basic: .string("password")
        case .token: .string("token")
        }
        return .object(["set": .bool(auth != .none), "kind": kind])
    }

    private static func credentials(_ command: Command, input: String?) throws -> ServerAuth {
        guard command.needsInput == .secret else { return .none }
        var secret = input ?? ""
        if secret.hasSuffix("\r\n") { secret.removeLast() }
        else if secret.hasSuffix("\n") { secret.removeLast() }
        guard !secret.trimmingCharacters(in: .whitespaces).isEmpty, CLIOutput.clean(secret) == secret,
              !secret.contains("\t") else { throw CLIProblem("invalid", "Enter a sign-in on one line.") }
        if command.options["token-stdin"] != nil {
            guard !secret.contains(where: \.isWhitespace) else { throw CLIProblem("invalid", "Use a token without spaces.") }
            return .token(secret)
        }
        guard let user = command.options["user"], !user.isEmpty, !user.contains(":"),
              CLIOutput.clean(user) == user, !user.contains("\t") else { throw CLIProblem("invalid", "Enter a username.") }
        return .basic(user: user, pass: secret)
    }
}

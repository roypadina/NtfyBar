import Foundation

extension CLI {
    static func messages(_ command: Command, state: CLIState, context: CLIContext) throws -> Outcome {
        let topics = try command.options["topic"].map { [try topic($0, state)] } ?? state.config.topics
        if command.subcommand == "count" {
            return answer(.array(topics.map { topic in
                let facts = state.live?.topics[topic.id] ?? .init()
                return .object(["topic": .string(topic.id.uuidString), "label": .string(topic.label),
                                "total": CLIOutput.number(facts.total), "unread": CLIOutput.number(facts.unread),
                                "lastAt": CLIOutput.date(facts.lastAt)])
            }), command, state)
        }
        let since = try command.options["since"].map { raw in
            if let interval = duration(raw) { return context.now.addingTimeInterval(-interval) }
            guard let date = time(raw, context: context, previous: true) else {
                throw CLIProblem("invalid", "Use a duration such as 24h or a time in HH:MM or ISO 8601 with a time zone.")
            }
            return date
        }
        let query = CLIMessageQuery(topicIDs: topics.map(\.id), since: since,
                                    unreadOnly: command.options["unread"] != nil,
                                    limit: command.options["limit"].flatMap(Int.init) ?? 50)
        return .work(.messages(query))
    }

    static func send(_ command: Command, input: String?, state: CLIState) throws -> Outcome {
        let selected = try command.options["topic"].map { try topic($0, state) }
        let legacy = command.verb == "--send"
        let composing = command.verb == "compose" || (legacy && selected.map { !state.config.commandsMaySend($0) } != false)
        if let selected {
            guard selected.enabled else { throw CLIProblem("invalid", "The topic is off. Turn it on in Settings › Topics.") }
            if !composing && !state.config.commandsMaySend(selected) {
                throw CLIProblem("protected", "Commands may not send to this topic. The user can allow it in Settings › Topics. To let the user send it: ntfybar compose …")
            }
        }
        let raw = command.options["text"] == "-" ? input : command.options["text"]
        let text = raw?.replacingOccurrences(of: "\r\n", with: "\n")
            .flatMapUnlessBlank()
        guard text != nil || !command.files.isEmpty else { throw CLIProblem("invalid", "Give a message or at least one file.") }
        let tags = (command.options["tags"] ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let request = CLISend(topicID: selected?.id, identity: selected.flatMap(state.config.commandIdentity),
                              text: text, title: command.options["title"],
                              priority: command.options["priority"].flatMap(Int.init) ?? 3,
                              tags: tags, files: command.files, legacy: legacy)
        return composing ? .work(.compose(request)) : .work(.send(request))
    }

    public static func finish(_ work: Work, _ result: WorkResult, state: CLIState,
                              context: CLIContext, json: Bool) -> CLIAnswer {
        let redactor = state.redactor()
        func done(_ value: JSONValue, exit: Int32 = 0) -> CLIAnswer {
            CLIOutput.done(value, json: json, redactor: redactor, exit: exit)
        }
        func refuse(_ code: String, _ message: String) -> CLIAnswer {
            CLIOutput.error(CLIProblem(code, message), json: json, redactor: redactor)
        }
        func refused(_ reason: WorkRefusal) -> CLIAnswer {
            switch reason {
            case .busy: return refuse("busy", "NtfyBar is busy. Try again.")
            case .failed: return refuse("failed", "The command failed.")
            case .invalidFiles: return refuse("invalid", "Use readable files outside NtfyBar's data folder.")
            case .rateLimited: return refuse("failed", "You can send up to 10 messages a minute. Try again later.")
            case .topicChanged: return refuse("protected", "The topic or its permission changed. Check Settings › Topics.")
            case .quietHours: return refuse("protected", "Quiet hours changed. Check Settings › General.")
            case .publishBusy: return refuse("busy", "Publish already has a draft or is sending. Finish it first.")
            }
        }
        switch (work, result) {
        case let (_, .refused(reason)): return refused(reason)
        case let (.test, .test(result)):
            let label: String = switch result {
            case .ok: "ok"
            case .refused: "refused"
            case .forbidden: "forbidden"
            case .unreachable: "unreachable"
            case .redirected: "redirected"
            case .invalidURL: "not-an-address"
            case .httpError: "error"
            }
            return done(.object(["ok": .bool(result == .ok), "result": .string(label)]), exit: result == .ok ? 0 : 1)
        case let (.send(request), .send(sent, uncertain, reason)):
            let count = min(max(0, sent), request.count)
            let topic = request.topicID.flatMap(state.config.topic)
            var answer = done(.object([
                "sent": CLIOutput.number(count), "of": CLIOutput.number(request.count), "uncertain": .bool(uncertain),
                "topic": request.topicID.map { .string($0.uuidString) } ?? .null, "label": topic.map { .string($0.label) } ?? .null
            ]), exit: count == request.count && !uncertain && reason == nil ? 0 : 1)
            if let reason, !answer.out.isEmpty { answer.err = refused(reason).err }
            return answer
        case let (.compose(request), .compose(opened)):
            guard opened else { return refuse("busy", "Publish already has a draft or is sending. Finish it first.") }
            let value: JSONValue = .object(["opened": .bool(true)])
            if request.legacy {
                var answer = done(value, exit: 1)
                answer.err = refuse("protected", "Opened Publish. Review it and press Send.").err
                return answer
            }
            return done(value)
        case let (.messages(query), .messages(messages, more)):
            let allowed = Set(query.topicIDs)
            let matching = messages.filter { message in
                allowed.contains(message.topicId) && state.config.topic(message.topicId) != nil
                    && (!query.unreadOnly || !message.read) && (query.since.map { message.date >= $0 } ?? true)
            }.sorted { $0.date > $1.date }
            let rows = matching.prefix(query.limit).compactMap { message in
                state.config.topic(message.topicId).map { messageRow(message, topic: $0, state: state) }
            }
            return done(.object(["messages": .array(rows), "more": .bool(more || matching.count > query.limit)]))
        default: return refuse("failed", "The app returned an unexpected result. Try again.")
        }
    }

    private static func messageRow(_ message: Message, topic: TopicConfig, state: CLIState) -> JSONValue {
        let visible = state.config.commandsMayRead(topic) && message.ntfy.topic == topic.topic
            && message.server != nil && message.server == state.config.server(topic.serverId)?.baseURL?.absoluteString
        var row: [String: JSONValue] = [
            "topic": .string(topic.id.uuidString), "label": .string(topic.label),
            "at": CLIOutput.date(message.date), "unread": .bool(!message.read), "hidden": .bool(!visible)
        ]
        if visible {
            row["priority"] = CLIOutput.number(message.priority)
            row["sent"] = .bool(message.sent)
            row["untrusted"] = CLIOutput.untrusted([
                "title": message.title.map(JSONValue.string) ?? .null,
                "text": message.ntfy.message.map(JSONValue.string) ?? .null,
                "tags": CLIOutput.strings(message.tags),
                "click": message.ntfy.click.map(JSONValue.string) ?? .null,
                "attachment": message.ntfy.attachment.map { attachment in
                    .object(["name": attachment.name.map(JSONValue.string) ?? .null,
                             "type": attachment.type.map(JSONValue.string) ?? .null,
                             "size": attachment.size.map { .number(Double($0)) } ?? .null])
                } ?? .null
            ])
        }
        return .object(row)
    }
}

private extension String {
    func flatMapUnlessBlank() -> String? {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
    }
}

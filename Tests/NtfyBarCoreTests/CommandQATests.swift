import Foundation
import XCTest
@testable import NtfyBarCore

/// The command line's rules, run in process on a made-up state: nothing is read from or written to disk.
final class CommandQATests: QACase {
    private func context() -> CLIContext {
        CLIContext(now: Date(timeIntervalSince1970: 1_798_614_000), timeZone: TimeZone(secondsFromGMT: 0)!,
                   newID: { UUID() }, randomTopicName: { "ntfybar-madeupexample0123456789" },
                   folderExists: { _ in false }, computerName: "Example")
    }

    private func run(_ args: [String], input: String? = nil, state: CLIState) -> Outcome {
        switch CLI.parse(args) {
        case let .answer(answer): return .answer(answer)
        case let .command(command): return CLI.run(command, input: input, state: state, context: context())
        }
    }

    func test_CP03_newServerAndTopicNeverReachACommandRule() throws {
        let other = TopicConfig(serverId: UUID(), topic: "qa-elsewhere", label: "Elsewhere")
        let command = RuleStep("builtin.runCommand", ["command": .string("true")])
        func state(_ rules: [Rule]) -> CLIState {
            var config = Config()
            config.servers = [ServerConfig(url: "https://qa.invalid")]
            config.topics = [other]
            return CLIState(config: config, rules: rules, live: .init(), version: "0")
        }

        // Adds the second server, then a topic on it. Returns what the topic add answered.
        func add(_ name: String, _ start: CLIState) -> (CLIState, Outcome)? {
            guard case let .saveConfig(config, answer) = run(["servers", "add", "https://qa-other.invalid"], state: start),
                  let server = config.servers.first(where: { $0.url.contains("qa-other") }) else {
                XCTFail("\(name): the server was not added")
                return nil
            }
            XCTAssertEqual(answer.exit, 0)
            var next = start
            next.config = config
            return (next, run(["topics", "add", "--label", "X", "--server", server.id.uuidString], state: next))
        }

        for enabled in [true, false] {
            let every = Rule(name: "Every", actions: [command], enabled: enabled)
            guard let (_, outcome) = add("every topic, enabled \(enabled)", state([every])) else { continue }
            guard case let .answer(refused) = outcome else {
                // A rule that is off runs nothing, and only the user can switch this one on.
                XCTAssertFalse(enabled, "the topic was added under an every-topic command rule")
                continue
            }
            XCTAssert(enabled, "refused although the rule is off")
            evidence("then-refused-\(enabled ? "on" : "off").txt", refused.err)
            XCTAssertEqual(refused.exit, 1)
            XCTAssert(refused.err.contains("topic automation is protected"), refused.err)
        }

        // No user step at all, and a command rule limited to another topic: neither blocks the add.
        let limited = Rule(name: "Limited", topicIds: [other.id], actions: [command])
        let harmless = Rule(name: "Harmless", actions: [RuleStep("builtin.notify")])
        for (name, rules) in [("harmless", [harmless]), ("limited", [limited])] {
            guard let (_, outcome) = add(name, state(rules)) else { continue }
            guard case let .saveConfig(config, answer) = outcome, let topic = config.topics.last, topic.label == "X" else {
                XCTFail("\(name): the topic add was refused")
                continue
            }
            evidence("then-added-\(name).txt", answer.out)
            XCTAssertFalse(topic.copyToClipboard || topic.copyAttachment || topic.downloadAttachments, name)
            XCTAssertNil(topic.command, name)
            XCTAssertNil(topic.runLatestCommand, name)
            XCTAssertNil(topic.popup.card, name)
        }
    }

    /// Protected switch as given, one topic with commands allowed to send, the rule steps these scenarios use.
    private func ruleState(_ rules: [Rule], allow: Bool, topic: TopicConfig) -> CLIState {
        var config = Config()
        config.servers = [ServerConfig(id: topic.serverId, url: "https://qa.invalid")]
        config.topics = [topic]
        config.commands.allowProtected = allow
        let steps: [CLIState.Step] = [
            .init(.init(id: "builtin.priority", kind: .condition, name: "Priority", description: "",
                        params: [ParamSpec("op", "Comparison", .choice, choices: [">=", "==", "<="]), ParamSpec("value", "Priority", .number)])),
            .init(.init(id: "builtin.runCommand", kind: .action, name: "Run command", description: "", params: [ParamSpec("command", "Command")]))
        ]
        return CLIState(config: config, rules: rules, live: .init(steps: steps), version: "0")
    }

    private func commandRule(on topic: UUID, enabled: Bool) -> Rule {
        Rule(name: "Mine", topicIds: [topic], conditions: [RuleStep("builtin.priority", ["op": .string(">="), "value": .number(5)])],
             actions: [RuleStep("builtin.runCommand", ["command": .string("QA_COMMAND_MARKER")])], enabled: enabled)
    }

    private func answer(_ outcome: Outcome) -> (rules: [Rule]?, answer: CLIAnswer)? {
        switch outcome {
        case let .answer(a): (nil, a)
        case let .saveRules(rules, a): (rules, a)
        default: nil
        }
    }

    func test_CP02_aCommandCannotWidenAUsersCommandAndSwitchItOn() throws {
        let topic = TopicConfig(serverId: UUID(), topic: "qa-rules", label: "Rules")
        let rule = commandRule(on: topic.id, enabled: true)
        var state = ruleState([rule], allow: true, topic: topic)
        let id = rule.id.uuidString

        guard let shown = answer(run(["rules", "show", id, "--json"], state: state)), shown.answer.exit == 0,
              var document = JSONValue.parse(shown.answer.out)?.object,
              document["actions"]?.array?.first?["hidden"] == .array([.string("command")]) else {
            return XCTFail("HARNESS: rules show did not give a document with a hidden command")
        }
        document["topicIds"] = .array([])
        document["conditions"] = .array([.object(["providerId": .string("builtin.priority"),
                                                  "params": .object(["op": .string(">="), "value": .number(1)])])])
        let input = String(decoding: try ConfigStore.encoder.encode(JSONValue.object(document)), as: UTF8.self)
        evidence("when-replace.json", input)

        guard let replaced = answer(run(["rules", "replace", id, "-", "--json"], input: input, state: state)),
              replaced.answer.exit == 0, let rules = replaced.rules else { return XCTFail("the replace was not saved") }
        XCTAssertEqual(rules.first?.topicIds, [])
        XCTAssertEqual(rules.first?.enabled, false)
        XCTAssertEqual(rules.first?.actions.first?.params["command"], .string("QA_COMMAND_MARKER"))
        state.rules = rules

        guard let on = answer(run(["rules", "on", id, "--json"], state: state)) else { return XCTFail("rules on gave no answer") }
        XCTAssertEqual(on.answer.exit, 1)
        XCTAssertNil(on.rules)
        XCTAssertEqual(JSONValue.parse(on.answer.err)?["error"]?["code"], .string("protected"), on.answer.err)
        let all = [shown, replaced, on].map { $0.answer.out + $0.answer.err }.joined()
        evidence("then-answers.txt", all)
        XCTAssertFalse(all.contains("QA_COMMAND_MARKER"))
    }

    // PD-5, today: the switch is asked for removing a rule, not for dropping its steps.
    func test_CP07_aSwitchedOffUserRuleCanBeRewrittenButNotRemoved() throws {
        let topic = TopicConfig(serverId: UUID(), topic: "qa-rules", label: "Rules")
        let rule = commandRule(on: topic.id, enabled: false)
        let state = ruleState([rule], allow: false, topic: topic)

        guard let removed = answer(run(["rules", "remove", rule.id.uuidString, "--yes", "--json"], state: state)),
              let replaced = answer(run(["rules", "replace", rule.id.uuidString, "-", "--json"], input: #"{"name":"Empty"}"#, state: state))
        else { return XCTFail("no answer") }
        evidence("then-answers.txt", "remove: \(removed.answer.err)\nreplace: \(replaced.answer.out)")
        XCTAssertNil(removed.rules)
        XCTAssertEqual(JSONValue.parse(removed.answer.err)?["error"]?["code"], .string("protected"), removed.answer.err)
        XCTAssertEqual(replaced.answer.exit, 0, replaced.answer.err)
        XCTAssertEqual(replaced.rules?.first?.name, "Empty")
        XCTAssertEqual(replaced.rules?.first?.actions, [])
        XCTAssertEqual(replaced.rules?.first?.enabled, false)
    }

    // PD-6, today: what comes before the refused file is sent.
    @MainActor
    func test_CP08_aRefusedSecondItemStillSendsTheText() async throws {
        let host = uniqueHost()
        StubProtocol.register(host) { req, _ in req.httpMethod == "GET" ? [.status(200)] : [.status(200), .line(#"{"id":"s1"}"#), .end] }
        let (engine, _) = try makeQAEngine(dir: sandbox, host: host, topic: "qa-send", topicId: UUID(), configure: {
            $0.topics[0].commandsSendFor = $0.commandIdentity(for: $0.topics[0])
        })
        let folder = sandbox.appendingPathComponent("a-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let state = CLIState(config: engine.config, live: .init(), version: "0")
        let args = ["send", "--json", "--topic", engine.config.topics[0].id.uuidString, "--text", "hello", folder.path]
        guard case let .work(work) = run(args, state: state), case let .send(batch) = work else {
            return XCTFail("HARNESS: no send work")
        }
        let result = await engine.sendCommand(batch)
        let answer = CLI.finish(work, result, state: state, context: context(), json: true)
        let posts = StubProtocol.requests(host).filter { $0.httpMethod != "GET" }.count
        evidence("then-answer.txt", "requests \(posts), exit \(answer.exit)\n\(answer.out)\(answer.err)")
        XCTAssertEqual(posts, 1)
        XCTAssertEqual(StubProtocol.bodies(host).map { String(decoding: $0, as: UTF8.self) }.filter { $0.contains("hello") }.count, 1)
        XCTAssertEqual(JSONValue.parse(answer.out)?["sent"], .number(1))
        XCTAssertEqual(JSONValue.parse(answer.out)?["of"], .number(2))
        XCTAssertEqual(answer.exit, 1)
    }

    func test_CP09_anAnswerNeverShowsAFullTopicName() throws {
        let name = "ntfybar-qa-secretname0123"
        var label = name
        label.insert("\u{200B}", at: label.index(label.startIndex, offsetBy: 12))
        let topic = TopicConfig(serverId: UUID(), topic: name, label: label)
        let state = ruleState([], allow: false, topic: topic)
        guard let listed = answer(run(["topics", "list"], state: state)), listed.answer.out.contains(topic.id.uuidString) else {
            return XCTFail("HARNESS: the topic is not listed")
        }
        evidence("then-answer.txt", listed.answer.out)
        let visible = String(listed.answer.out.unicodeScalars.filter { $0 != "\u{200B}" }.map(Character.init))
        XCTAssertFalse(visible.contains(name), "the full topic name is in the answer")
    }
}


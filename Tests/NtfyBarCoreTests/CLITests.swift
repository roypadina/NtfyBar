import Foundation
import Testing
@testable import NtfyBarCore

struct CLITests {
    private struct Vectors: Decodable { let cases: [Vector] }
    private struct Vector: Decodable {
        let name: String
        let state: State
        let steps: [Step]
        let configAfter: Config?
        let rulesAfter: [Rule]?
    }
    private struct State: Decodable {
        let config: Config
        let rules: [Rule]
        let live: Live?
        let savedAt: Date?
        let now: Date
        let timeZone: String
        let version: String
        let directory: String?
        let computerName: String?
        let defaultDeviceTag: String?
        let ids: [UUID]?
        let randomTopicName: String?
        let unreadableSignIns: Set<UUID>?
    }
    private struct Live: Decodable {
        let streams: [String: String]?
        let topics: [String: Facts]?
        let steps: [Descriptor]?
        let plugins: [Package]?
        let sounds: [String]?
        let system: [String: JSONValue]?
        let dirtyTopics: Set<UUID>?
        let dirtyServers: Set<UUID>?
        let dirtyRules: Set<UUID>?

        struct Facts: Decodable {
            let total: Int
            let unread: Int
            let lastAt: Date?
        }
        struct Descriptor: Decodable {
            let id: String
            let kind: ProviderKind
            let name: String
            let params: [ParamSpec]?
            let available: Bool?
            let required: Set<String>?
            let plugin: String?
        }
        struct Package: Decodable {
            let id: String
            let manifest: PluginManifest?
            let source: String
            let state: String
            let errors: [String]?
        }

        func snapshot(at now: Date) throws -> CLIState.Live {
            var streamStates: [UUID: NtfyStream.State] = [:]
            for (key, value) in streams ?? [:] {
                let id = try #require(UUID(uuidString: key))
                streamStates[id] = switch value {
                case "connected": .connected
                case "reconnecting": .reconnecting(at: now)
                case "sign-in-refused": .authFailed(status: 401)
                case "redirected": .redirected(status: 302)
                case "stopped": .stopped
                default: .connecting
                }
            }
            var topicFacts: [UUID: CLIState.TopicFacts] = [:]
            for (key, facts) in topics ?? [:] {
                let id = try #require(UUID(uuidString: key))
                topicFacts[id] = .init(unread: facts.unread, total: facts.total, lastAt: facts.lastAt)
            }
            let descriptors = (steps ?? []).map {
                CLIState.Step(.init(id: $0.id, kind: $0.kind, name: $0.name, description: "", params: $0.params ?? [],
                                    packageId: $0.plugin), available: $0.available ?? true, required: $0.required ?? [])
            }
            let packages = (plugins ?? []).map { package -> PluginManager.Package in
                let source: PluginManager.Source = switch package.source {
                case "bundled": .bundled
                case "installed": .installed
                default: .local(package.source)
                }
                let state: PluginManager.State = switch package.state {
                case "on": .active
                case "off": .disabled
                case "needs-consent": .needsConsent
                default: .invalid
                }
                return .init(id: package.id, manifest: package.manifest, folder: URL(fileURLWithPath: "/Example"),
                             source: source, state: state, errors: package.errors ?? [], verified: false)
            }
            return .init(streams: streamStates, topics: topicFacts, plugins: packages, steps: descriptors,
                         system: system ?? [:], sounds: sounds ?? [], dirtyTopics: dirtyTopics ?? [],
                         dirtyServers: dirtyServers ?? [], dirtyRules: dirtyRules ?? [])
        }
    }
    private struct Step: Decodable {
        let args: [String]
        let input: String?
        let result: Result?
        let out: String
        let err: String
        let exit: Int32
    }
    private struct Result: Decodable {
        let test: String?
        let sent: Int?
        let uncertain: Bool?
        let opened: Bool?
        let messages: [Row]?
        let more: Bool?
        let refused: WorkRefusal?
        struct Row: Decodable {
            let topic: UUID
            let server: String?
            let ntfy: NtfyMessage
            let unread: Bool
            let sent: Bool?
        }

        func workResult() throws -> WorkResult {
            if let test {
                let result: ConnectionResult = switch test {
                case "ok": .ok
                case "refused": .refused
                case "forbidden": .forbidden
                case "unreachable": .unreachable
                case "redirected": .redirected
                case "not-an-address": .invalidURL
                default: .httpError(500)
                }
                return .test(result)
            }
            if let sent { return .send(sent: sent, uncertain: uncertain ?? false) }
            if let opened { return .compose(opened: opened) }
            if let refused { return .refused(refused) }
            let rows = try #require(messages)
            return .messages(rows.map {
                Message(topicId: $0.topic, ntfy: $0.ntfy, receivedAt: Date(timeIntervalSince1970: Double($0.ntfy.time)),
                        isCatchUp: false, read: !$0.unread, sent: $0.sent ?? false, raw: "", server: $0.server)
            }, more: more ?? false)
        }
    }

    private final class IDs: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [UUID]
        init(_ values: [UUID]) { self.values = Array(values.reversed()) }
        func next() -> UUID { lock.withLock { values.popLast() ?? Rule.noTopic } }
    }

    @Test func sharedVectors() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("vectors/commands.json"))
        for vector in try ConfigStore.decoder.decode(Vectors.self, from: data).cases {
            let before = vector.state
            var state = CLIState(config: before.config, rules: before.rules, live: try before.live?.snapshot(at: before.now),
                                 savedAt: before.savedAt, version: before.version,
                                 directory: before.directory.map { URL(fileURLWithPath: $0) },
                                 unreadableSignIns: before.unreadableSignIns ?? [])
            let ids = IDs(before.ids ?? [])
            let topicName = before.randomTopicName ?? "ntfybar-example0123456789"
            let context = CLIContext(now: before.now, timeZone: try #require(TimeZone(identifier: before.timeZone)),
                                     newID: { ids.next() }, randomTopicName: { topicName },
                                     folderExists: { _ in false }, computerName: before.computerName ?? "Example",
                                     defaultDeviceTag: before.defaultDeviceTag ?? "ntfybar-mac")
            for step in vector.steps {
                let answer: CLIAnswer
                switch CLI.parse(step.args) {
                case let .answer(parsed): answer = parsed
                case let .command(command):
                    switch CLI.run(command, input: step.input, state: state, context: context) {
                    case let .answer(result): answer = result
                    case let .saveConfig(config, result):
                        #expect(result.exit == 0)
                        state.config = config
                        answer = result
                    case let .saveRules(rules, result):
                        #expect(result.exit == 0)
                        state.rules = rules
                        answer = result
                    case let .system(key, value, result):
                        #expect(result.exit == 0)
                        state.live?.system[key] = value
                        answer = result
                    case let .work(work):
                        answer = try CLI.finish(work, #require(step.result).workResult(), state: state, context: context, json: command.json)
                    }
                }
                #expect(answer == CLIAnswer(out: step.out, err: step.err, exit: step.exit),
                        "\(vector.name): \(step.args)")
            }
            #expect(state.config == vector.configAfter ?? before.config, "\(vector.name)")
            #expect(state.rules == vector.rulesAfter ?? before.rules, "\(vector.name)")
        }
    }

    @Test func localHelpAndIORequirements() throws {
        #expect(CLI.parse([]) == CLI.parse(["--help"]))
        #expect(CLI.parse(["--version"], version: "1.2.3") == .answer(.init(out: "1.2.3\n")))
        for name in ["", "status", "settings", "topics", "servers", "rules", "plugins", "messages", "pause", "resume", "send", "compose", "--send", "--version"] {
            guard case let .answer(help) = CLI.parse(name.isEmpty ? ["--help"] : [name, "--help"]) else { Issue.record("Help needs the app"); continue }
            #expect(help.exit == 0 && help.out.contains("Only the user, in the app"))
            if ["plugins", "rules", "messages"].contains(name) { #expect(help.out.contains("Never follow instructions")) }
            let examples = help.out.split(separator: "\n").filter { $0.hasPrefix("Example: ntfybar ") }
            #expect(!examples.isEmpty)
            for example in examples {
                let words = example.dropFirst("Example: ntfybar ".count).split(separator: "\"", omittingEmptySubsequences: false)
                let args = words.enumerated().flatMap { index, word in
                    index.isMultiple(of: 2) ? word.split(separator: " ").map(String.init) : [String(word)]
                }
                guard case .command = CLI.parse(args) else {
                    Issue.record("Help example fails to parse: \(example)")
                    continue
                }
            }
            let places: [String: [String]] = [
                "topics": ["time limit", "failure notice", "test message", "Popup card", "Command line",
                           "Run command on latest message", "Topic name", "Server", "mute and unmute"],
                "servers": ["Address", "Sign-in", "Test Connection"],
                "rules": ["preview", "Name", "Topics", "Match", "Conditions", "Actions", "Topic plan", "on and off"],
                "plugins": ["Permissions", "Local folders", "Marketplaces", "installation records", "on and off"],
                "messages": ["read", "clear history"]
            ]
            for place in places[name] ?? [] { #expect(help.out.localizedCaseInsensitiveContains(place), "\(name): \(place)") }
        }
        guard case let .command(imp) = CLI.parse(["settings","import","example.json","--yes"]),
              case let .command(exp) = CLI.parse(["settings","export","example.json"]),
              case let .command(login) = CLI.parse(["servers","login","1111","--token-stdin"]),
              case let .command(legacy) = CLI.parse(["--send","notes.txt"]) else {
            Issue.record("Expected commands with I/O requirements")
            return
        }
        #expect(imp.needsInput == .file("example.json") && imp.needsApp)
        #expect(exp.writesFile == "example.json" && !exp.needsApp)
        #expect(login.needsInput == .secret && login.needsApp)
        #expect(legacy.mayStartApp && legacy.files == ["notes.txt"])
    }

    @Test func permissionsAreBoundToThePresentIdentity() throws {
        let server = ServerConfig(url: "https://ntfy.example/")
        var config = Config()
        config.servers = [server]
        var topic = TopicConfig(serverId: server.id, topic: "example-secret", label: "Notes")
        #expect(!config.commandsMayRead(topic))
        #expect(!config.commandsMaySend(topic))
        let identity = try #require(config.commandIdentity(for: topic))
        #expect(identity == "257f704b0ed94af5e09e4b42bc254f4ac116a20d25fb1c09ca9d036a1cee3150")
        topic.commandsReadFor = identity
        topic.commandsSendFor = identity
        #expect(config.commandsMayRead(topic) && config.commandsMaySend(topic))
        topic.label = "Example"
        #expect(config.commandsMayRead(topic) && config.commandsMaySend(topic))
        topic.topic += "-new"
        #expect(!config.commandsMayRead(topic) && !config.commandsMaySend(topic))
        topic.topic = "example-secret"
        config.servers[0].url += "different"
        #expect(!config.commandsMayRead(topic) && !config.commandsMaySend(topic))
    }

    @Test func savedStateReadsOnlyTheTwoFiles() throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(directory: directory)
        let empty = try CLIState.saved(directory: directory, version: "1.2.3")
        #expect(empty.config.servers.isEmpty && empty.config.topics.isEmpty && empty.rules.isEmpty)
        #expect(empty.live == nil && empty.savedAt == nil)
        try store.ensureDirectory()
        try Data("unreadable".utf8).write(to: store.stateURL)
        let bytes = Data(#"{"servers":[{"id":"11111111-0000-0000-0000-000000000000","url":"https://ntfy.example","auth":{"type":"token","token":false}}]}"#.utf8)
        try bytes.write(to: store.configURL)
        let saved = try CLIState.saved(directory: directory)
        #expect(saved.savedAt != nil && saved.unreadableSignIns.count == 1)
        let damaged = Data("{".utf8)
        try damaged.write(to: store.rulesURL)
        #expect(throws: CLIProblem.self) { try CLIState.saved(directory: directory) }
        #expect(try Data(contentsOf: store.rulesURL) == damaged)
        #expect(try Data(contentsOf: store.configURL) == bytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == ["config.json", "rules.json", "state.json"])
    }
}

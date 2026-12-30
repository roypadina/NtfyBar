import Foundation
import os
import Testing
@testable import NtfyBarCore

@MainActor
struct CLIEngineTests {
    @Test(arguments: [true, false]) func detectsAnEditToEitherFile(configEdited: Bool) throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(directory: directory)
        try store.saveConfig(Config())
        try store.saveRules(RulesFile())
        let engine = try Engine(store: store, session: StubProtocol.session())
        let changed = configEdited ? store.configURL : store.rulesURL
        let untouched = configEdited ? store.rulesURL : store.configURL
        let initial = try Data(contentsOf: untouched)
        #expect(throws: CLIProblem.self) {
            _ = try engine.commandChange { config, rules, _ in
                try Data("{}".utf8).write(to: changed)
                var config = config
                config.commands.allowProtected = true
                return configEdited ? .saveRules(rules + [Rule(name: "Example")], CLIAnswer())
                    : .saveConfig(config, CLIAnswer())
            }
        }
        #expect(try Data(contentsOf: untouched) == initial)
        #expect(try Data(contentsOf: changed) == Data("{}".utf8))
        #expect(!engine.config.commands.allowProtected)
        #expect(engine.rules.rules.isEmpty)
    }

    @Test func unreadableRulesAreLeftAlone() throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(directory: directory)
        try store.saveConfig(Config())
        let engine = try Engine(store: store, session: StubProtocol.session())
        try Data("bad".utf8).write(to: store.rulesURL)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(throws: CLIProblem.self) {
            _ = try engine.commandChange { _, _, _ in
                Issue.record("The command must not run")
                return .answer(CLIAnswer())
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == files.sorted())
        #expect(try Data(contentsOf: store.rulesURL) == Data("bad".utf8))
    }

    @Test(arguments: [true, false]) func removedSettingsAreNeverRecreated(configFile: Bool) throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(directory: directory)
        try store.saveConfig(Config())
        try store.saveRules(.init(rules: [Rule(name: "Example")]))
        let engine = try Engine(store: store, session: StubProtocol.session())
        let removed = configFile ? store.configURL : store.rulesURL
        try FileManager.default.removeItem(at: removed)
        do {
            try engine.commandChange { _, _, _ in
                Issue.record("A previously present file is missing")
                return .answer(CLIAnswer())
            }
            Issue.record("Expected a read failure")
        } catch let problem as CLIProblem {
            #expect(problem.code == "failed")
            #expect(problem.message == removed.lastPathComponent + " can't be read.")
        }
        #expect(engine.rules.rules.first?.name == "Example")
        #expect(!FileManager.default.fileExists(atPath: removed.path))
    }

    @Test func ruleWithoutStoredIDKeepsItsRunningID() throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(directory: directory)
        try Data(#"{"rules":[{"name":"Example"}]}"#.utf8).write(to: store.rulesURL)
        let engine = try Engine(store: store, session: StubProtocol.session())
        let id = engine.rules.rules.first?.id
        try engine.commandChange { _, rules, _ in
            #expect(rules.first?.id == id)
            return .answer(CLIAnswer())
        }
    }

    @Test func savedReaderRejectsDanglingLinkAndAttachmentCheckRejectsItsExternalTarget() throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(directory: directory.appendingPathComponent("data"))
        try store.ensureDirectory()
        let target = directory.appendingPathComponent("example.json")
        try FileManager.default.createSymbolicLink(at: store.configURL, withDestinationURL: target)
        #expect(throws: CLIProblem.self) { _ = try CLIState.saved(directory: store.directory) }
        try Data("{}".utf8).write(to: target)
        #expect(!Outgoing.isCommandFile(target, excluding: store.directory))
    }

    @Test func failedSaveDoesNotChangeDiskOrLiveSettings() throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(directory: directory)
        try store.saveConfig(Config())
        try store.saveRules(RulesFile())
        let engine = try Engine(store: store, session: StubProtocol.session())
        let config = try Data(contentsOf: store.configURL)
        let rules = try Data(contentsOf: store.rulesURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        do {
            try engine.commandChange { config, _, _ in
                var next = config
                next.commands.allowProtected = true
                return .saveConfig(next, CLIAnswer())
            }
            Issue.record("The save should fail")
        } catch let problem as CLIProblem {
            #expect(problem.code == "failed")
        }
        #expect(!engine.config.commands.allowProtected)
        #expect(try Data(contentsOf: store.configURL) == config)
        #expect(try Data(contentsOf: store.rulesURL) == rules)
    }

    @Test(arguments: ["permission", "identity", "quiet hours", "deadline"]) func rechecksBetweenMessages(change: String) async throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = uniqueHost()
        let changed = DispatchSemaphore(value: 0)
        StubProtocol.register(host) { request, _ in
            guard request.httpMethod != "GET" else { return [.status(403), .end] }
            return [.until { changed.wait(timeout: .now()) == .success }, .status(200), .data(Data("{\"id\":\"example\"}".utf8)), .end]
        }
        let noon = try #require(Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()))
        let clock = OSAllocatedUnfairLock(initialState: noon)
        let (engine, topic) = try sender(in: directory, host: host, now: { clock.withLock { $0 } })
        let file = directory.appendingPathComponent("example.txt")
        try Data("example".utf8).write(to: file)
        let batch = try request(engine, topic, text: "first", files: [file.path])
        let sending = Task { await engine.sendCommand(batch) }

        for _ in 0..<100 where publishRequests(host).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(publishRequests(host).count == 1)
        do {
            try engine.update { config in
                switch change {
                case "permission": config.topics[0].commandsSendFor = nil
                case "identity":
                    let other = ServerConfig(url: "https://other.example")
                    config.servers.append(other)
                    config.topics[0].serverId = other.id
                    config.topics[0].commandsSendFor = config.commandIdentity(for: config.topics[0])
                case "deadline": clock.withLock { $0 = $0.addingTimeInterval(601) }
                default:
                    config.quietHours.enabled = true
                    config.quietHours.start = "11:00"
                    config.quietHours.end = "13:00"
                    config.quietHours.maxPriority = 1
                }
            }
        } catch {
            changed.signal()
            throw error
        }
        changed.signal()
        checkSent(await sending.value, expected: 1)
        #expect(publishRequests(host).count == 1)
    }

    @Test func reservesTheWholeBatchAndSharesTheRateLimit() async throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = uniqueHost()
        StubProtocol.register(host) { request, _ in
            request.httpMethod == "GET" ? [.status(403), .end] : [.status(200), .data(Data("{\"id\":\"example\"}".utf8)), .end]
        }
        let (engine, topic) = try sender(in: directory, host: host)
        let file = directory.appendingPathComponent("example.txt")
        try Data("example".utf8).write(to: file)
        let large = try request(engine, topic, text: "message", files: Array(repeating: file.path, count: 10))
        if case .send(0, false, .rateLimited) = await engine.sendCommand(large) {} else { Issue.record("Oversized batch was not refused") }
        #expect(publishRequests(host).isEmpty)
        let small = try request(engine, topic, text: "message", files: [file.path])
        for _ in 0..<5 { checkSent(await engine.sendCommand(small), expected: 2) }
        if case .send(0, false, .rateLimited) = await engine.sendCommand(small) {} else { Issue.record("Budget was not shared") }
        #expect(publishRequests(host).count == 10)
        #expect(engine.config.publish.lastTopicId == topic.id)
        let first = try #require(StubProtocol.bodies(host).first)
        let json = try #require(JSONSerialization.jsonObject(with: first) as? [String: Any])
        #expect(json["title"] as? String == "Example Mac")
        #expect(json["tags"] as? [String] == ["example-device"])
    }

    @Test func uncertainDeliveryAndAFileLinkIntoData() async throws {
        let directory = tempDir()
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = uniqueHost()
        StubProtocol.register(host) { _, _ in [.status(503), .end] }
        let (engine, topic) = try sender(in: directory, host: host)
        let link = directory.appendingPathComponent("example.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: engine.store.configURL)
        let forbidden = try request(engine, topic, text: nil, files: [link.path])
        checkSent(await engine.sendCommand(forbidden), expected: 0)
        #expect(publishRequests(host).isEmpty)
        let uncertain = try request(engine, topic, text: "example", files: [])
        checkSent(await engine.sendCommand(uncertain), expected: 0, uncertain: true)
        #expect(publishRequests(host).count == 1)
    }

    private func publishRequests(_ host: String) -> [URLRequest] {
        StubProtocol.requests(host).filter { $0.httpMethod != "GET" }
    }

    private func sender(in directory: URL, host: String, now: @escaping @Sendable () -> Date = { Date() }) throws -> (Engine, TopicConfig) {
        let store = ConfigStore(directory: directory.appendingPathComponent("data"))
        let server = ServerConfig(url: "https://" + host)
        var config = Config()
        var topic = TopicConfig(serverId: server.id, topic: "private-topic-example", label: "Notes")
        config.servers = [server]
        topic.commandsSendFor = config.commandIdentity(for: topic)
        config.topics = [topic]
        config.publish.title = "Example Mac"
        config.publish.deviceTag = "example-device"
        try store.saveConfig(config)
        return (try Engine(store: store, session: StubProtocol.session(), now: now), topic)
    }

    private func request(_ engine: Engine, _ topic: TopicConfig, text: String?, files: [String]) throws -> CLISend {
        let args = ["send", "--topic", topic.id.uuidString] + (text.map { ["--text", $0] } ?? []) + ["--"] + files
        let context = CLIContext(now: Date(), timeZone: .current, newID: { UUID() }, randomTopicName: { "example" }, folderExists: { _ in false })
        let state = CLIState(config: engine.config, live: .init(), version: "0")
        guard case .command(let command) = CLI.parse(args),
              case .work(.send(let batch)) = CLI.run(command, input: nil, state: state, context: context) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        return batch
    }

    private func checkSent(_ result: WorkResult, expected: Int, uncertain: Bool = false) {
        guard case let .send(sent, unsure, _) = result else { Issue.record("Expected a send result"); return }
        #expect(sent == expected)
        #expect(unsure == uncertain)
    }

}

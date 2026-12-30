import Foundation
@testable import NtfyBarCore
import XCTest
@testable import NtfyBarApp

/// Commands run in process against an app model on a sandbox store (H14).
@MainActor
final class CommandQAHostTests: QACase {
    private func run(_ args: [String], _ app: QAApp) async -> CLIAnswer {
        guard case let .command(command) = CLI.parse(args) else {
            XCTFail("HARNESS: not a command: \(args)")
            return CLIAnswer(exit: 2)
        }
        return await CommandLineHost(model: app.model).run(command, input: nil)
    }

    private func allow(_ app: QAApp, _ index: Int = 0) throws {
        try app.engine.update {
            $0.topics[index].commandsReadFor = $0.commandIdentity(for: $0.topics[index])
            $0.topics[index].commandsSendFor = $0.commandIdentity(for: $0.topics[index])
        }
    }

    func test_CP01_messagesFromATopicsOldNameOrServerStayHidden() async throws {
        let changes: [(String, (inout Config) -> Void)] = [
            ("name", { $0.topics[0].topic = "ntfybar-qa-renamed" }),
            ("server", { $0.servers[0].url = "https://qa2.invalid" })
        ]
        for (kind, change) in changes {
            let app = try QAApp(sandbox: sandbox, topics: ["Builds"])
            defer { app.close() }
            try allow(app)
            let topic = app.engine.config.topics[0]
            // One from the present name and server, one from an earlier server.
            for (id, server) in [("now", "https://qa.invalid"), ("older", "https://qa-old.invalid")] {
                let n = NtfyMessage(id: id, time: Int64(Date().timeIntervalSince1970) - 100, topic: topic.topic, message: "qa-secret \(id)")
                app.engine.history.insert(Message(topicId: topic.id, ntfy: n, receivedAt: Date(), isCatchUp: false,
                                                  raw: String(decoding: try JSONEncoder().encode(n), as: UTF8.self), server: server))
            }
            func list(_ step: String) async -> (out: String, rows: [JSONValue]) {
                let answer = await run(["messages", "list", "--json"], app)
                evidence("then-\(kind)-\(step).json", answer.out + answer.err)
                return (answer.out + answer.err, JSONValue.parse(answer.out)?["messages"]?.array ?? [])
            }

            let before = await list("before")
            XCTAssert(before.out.contains("qa-secret now"), "HARNESS: the present message is not readable to begin with")
            XCTAssertFalse(before.out.contains("qa-secret older"), kind)

            try app.engine.update(change)
            for step in ["changed", "granted-again"] {
                if step == "granted-again" {
                    try allow(app)
                    XCTAssert(app.engine.config.commandsMayRead(app.engine.config.topics[0]), "HARNESS: not granted again")
                }
                let after = await list(step)
                XCTAssertEqual(after.rows.count, 2, "\(kind) \(step)")
                for row in after.rows {
                    XCTAssertEqual(row["hidden"], .bool(true), "\(kind) \(step)")
                    XCTAssertNil(row["untrusted"], "\(kind) \(step)")
                }
                XCTAssertFalse(after.out.contains("qa-secret"), "\(kind) \(step)")
            }
        }
    }

    func test_CP04_aProgramOrLibraryFolderIsNoDownloadFolder() throws {
        let fm = FileManager.default
        let home = sandbox.appendingPathComponent("home", isDirectory: true)
        let data = sandbox.appendingPathComponent("data", isDirectory: true)
        for folder in ["Library/LaunchAgents", "Applications", "Downloads"] {
            try fm.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: data, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: home.appendingPathComponent("Apps-link"), withDestinationURL: home.appendingPathComponent("Applications"))
        func ask(_ folder: String) -> String? {
            CommandLineHost.downloadDirectory(home.appendingPathComponent(folder).path, home: home.path, data: data.path)
        }
        let asked = ["Downloads", "Applications", "library/LaunchAgents", "Apps-link"]
        evidence("then-answers.txt", asked.map { "\($0): \(ask($0) == nil ? "refused" : "accepted")" }.joined(separator: "\n"))
        XCTAssertNotNil(ask("Downloads"), "HARNESS: an ordinary folder is refused")
        XCTAssertNil(ask("library/LaunchAgents"))
        XCTAssertNil(ask("Applications"))
        XCTAssertNil(ask("Apps-link"))
    }

    func test_CP05_theExportedLogHoldsNoTopicNameSignInOrText() async throws {
        let topicMarker = "ntfybar-qa-topicmarker9137", token = "QATOKENMARKER9137", text = "QAMESSAGEMARKER9137"
        let host = "cp05.qa.invalid"
        QAStubHTTP.register(host) { $0.httpMethod == "GET" ? (401, "{}") : (403, "{}") }
        // The command runs in a login shell: it reads no start-up file of this user (H11).
        let zdotdir = ProcessInfo.processInfo.environment["ZDOTDIR"]
        setenv("ZDOTDIR", sandbox.path, 1)
        defer { if let zdotdir { setenv("ZDOTDIR", zdotdir, 1) } else { unsetenv("ZDOTDIR") } }
        let download = sandbox.appendingPathComponent("downloads").path
        let command = CommandSettings(command: "printf %s \(text)")
        let app = try QAApp(sandbox: sandbox, topics: ["Builds"], session: QAStubHTTP.session()) {
            $0.servers[0] = ServerConfig(id: $0.servers[0].id, url: "https://\(host)", auth: .token(token))
            $0.topics[0].topic = topicMarker
            $0.downloadDir = download
            $0.topics[0].command = command
        }
        defer { app.close() }
        let topic = app.engine.config.topics[0]
        // A second of slack: the log store's timestamps are not exactly Date()'s.
        let since = Date(), from = since.addingTimeInterval(-1)
        func triggered() throws -> [LogExport.Entry] { try LogExport.entries().filter { $0.time >= from } }
        // One entry per category that only this scenario's trigger writes like this.
        let wanted = [("stream", "rejected credentials"), ("publish", "publish failed"), ("app", "attachment:"),
                      ("dispatch", "action builtin.publish"), ("command", "command queue full")]
        func missing(_ entries: [LogExport.Entry]) -> [String] {
            wanted.filter { want in !entries.contains { $0.category == want.0 && $0.text.contains(want.1) } }.map(\.0)
        }

        app.engine.start()  // refused sign-in
        _ = try? await app.engine.send([.text(text)], topicId: topic.id, title: "QA", tags: [], priority: 3)  // failed publish
        let n = NtfyMessage(id: "m1", time: Int64(since.timeIntervalSince1970), topic: topicMarker, message: text,
                            attachment: NtfyAttachment(name: "a.txt", url: "https://qa.invalid/file/a.txt", type: "text/plain", size: 3))
        let m = Message(topicId: topic.id, ntfy: n, receivedAt: Date(), isCatchUp: false,
                        raw: String(decoding: try JSONEncoder().encode(n), as: UTF8.self))
        app.engine.history.insert(m)
        app.model.performer.perform([.notify(m, label: "Builds"), .attachment(m, copyAfterSec: nil)])  // failed download
        let broken = Rule(name: "Broken", conditions: [RuleStep("builtin.priority", ["op": .string(">="), "value": .number(1)])],
                          actions: [RuleStep("builtin.publish", ["topicId": .string("none"), "message": .string(text)])])
        _ = RuleEngine(rules: [broken], registry: app.engine.dispatcher.rules.registry)
            .evaluate(m, topic: topic, config: app.engine.config)  // failing rule
        // 55 at once: one runs, the queue holds 50, the rest is an error entry. Info entries ("command exit") can be
        // dropped by the log store, so the entry this scenario asks for is the queue's error.
        var exit: Int32?
        for _ in 0..<55 {
            app.engine.runCommand(command, message: m, onFailure: { _ in }, onResult: { exit = exit ?? $0.exitCode })
        }
        _ = await qaEventually { exit != nil }
        XCTAssertEqual(exit, 0, "HARNESS: the command did not run")
        try app.engine.update { $0.topics[0].command = nil }  // what still waits is no longer wanted

        for _ in 0..<100 where !missing((try? triggered()) ?? []).isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        let entries: [LogExport.Entry]
        do { entries = try triggered() } catch { return XCTFail("HARNESS: the test process cannot read its log store: \(error)") }
        guard let file = try LogExport.write(entries, to: sandbox.appendingPathComponent("log")) else {
            return XCTFail("HARNESS: nothing to export")
        }
        let written = try String(contentsOf: file, encoding: .utf8)
        evidence("then-exported.log", written)
        XCTAssertEqual(missing(entries), [], "a category that was triggered has no entry")
        for marker in [topicMarker, token, text] { XCTAssertFalse(written.contains(marker), marker) }
    }

    // PD-4, today: the permission is bound to the address and comes back with it.
    func test_CP06_aPermissionComesBackWithTheAddress() throws {
        let app = try QAApp(sandbox: sandbox, topics: ["Builds"])
        defer { app.close() }
        try allow(app)
        var seen = ""
        for (address, expected) in [("https://qa-b.invalid", false), ("https://qa.invalid", true)] {
            try app.engine.update { $0.servers[0].url = address }
            let config = app.engine.config
            let read = config.commandsMayRead(config.topics[0]), send = config.commandsMaySend(config.topics[0])
            seen += "\(address): read \(read), send \(send)\n"
            XCTAssertEqual(read, expected, address)
            XCTAssertEqual(send, expected, address)
        }
        evidence("then-permissions.txt", seen)
    }

    // PD-9, today: a command send counts as the last topic sent to.
    func test_CP10_aCommandSendSetsTheTopicPublishStartsWith() async throws {
        let host = "cp10.qa.invalid"
        QAStubHTTP.register(host) { $0.httpMethod == "GET" ? (200, "") : (200, #"{"id":"s1"}"#) }
        let app = try QAApp(sandbox: sandbox, session: QAStubHTTP.session()) {
            $0.servers[0].url = "https://\(host)"
            $0.publish.lastTopicId = $0.topics[0].id
            $0.topics[1].commandsSendFor = $0.commandIdentity(for: $0.topics[1])
        }
        defer { app.close() }
        let ids = app.engine.config.topics.map(\.id)
        XCTAssertEqual(app.model.lastPublishTopic?.id, ids[0], "HARNESS: the first topic is not the last one sent to")
        let answer = await run(["send", "--topic", ids[1].uuidString, "--text", "x"], app)
        XCTAssertEqual(answer.exit, 0, answer.err)
        let draft = PublishDraft(title: "")
        draft.selectDefaultTopic(app.model.lastPublishTopic?.id, enabled: ids)
        evidence("then-draft.txt", "first \(ids[0]), command sent to \(ids[1]), draft picks \(draft.topicId?.uuidString ?? "none")")
        XCTAssertEqual(draft.topicId, ids[1])
    }
}

/// Answers every request of a registered host with one status and body.
final class QAStubHTTP: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: @Sendable (URLRequest) -> (Int, String)] = [:]

    static func register(_ host: String, _ handler: @escaping @Sendable (URLRequest) -> (Int, String)) {
        lock.withLock { handlers[host] = handler }
    }

    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [QAStubHTTP.self]
        return URLSession(configuration: c)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let handler = Self.lock.withLock { Self.handlers[request.url?.host ?? ""] }
        let (status, body) = handler?(request) ?? (404, "")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

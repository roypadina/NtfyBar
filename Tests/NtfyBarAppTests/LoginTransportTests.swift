import NtfyBarCore
import XCTest

@MainActor
final class LoginTransportTests: XCTestCase {
    func testConnectionUsesOnlyTheEditedOriginAndNeverSaves() async throws {
        let saved = try LoopbackHTTP(), other = try LoopbackHTTP()
        defer { saved.stop(); other.stop() }
        let savedURL = try await saved.start(), otherURL = try await other.start()
        let server = ServerConfig(url: savedURL.absoluteString, auth: .token("tk_example"))
        let store = ConfigStore(directory: temporaryFolder())
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var config = Config()
        config.servers = [server]
        try store.saveConfig(config)
        let before = try Data(contentsOf: store.configURL)
        let engine = try Engine(store: store, now: { Date(timeIntervalSince1970: 1234) })

        var draft = server
        draft.url += "/ntfy"
        let result = await engine.testConnection(draft, topics: ["notes", "bad/name", "notes", "home"])
        XCTAssertEqual(result, .ok)
        XCTAssertEqual(saved.requests.map(\.method), ["GET"])
        XCTAssertEqual(saved.requests.map(\.target), ["/ntfy/notes,home/json?poll=1&since=1234"])
        XCTAssertEqual(saved.requests.map(\.authorization), ["Bearer tk_example"])

        draft.url = otherURL.absoluteString
        _ = await engine.testConnection(draft, topics: ["notes"])
        XCTAssertEqual(other.requests.map(\.target), ["/v1/account"])
        XCTAssertEqual(other.requests.map(\.authorization), [nil], "the saved token belongs to the saved origin")
        draft.auth = .basic(user: "notes", pass: "example")
        _ = await engine.testConnection(draft, topics: ["notes"])
        XCTAssertEqual(other.requests.last?.authorization, draft.auth.headerValue)
        _ = await engine.testConnection(ServerConfig(url: savedURL.absoluteString), topics: ["notes"])
        XCTAssertEqual(saved.requests.last?.target, "/v1/account")
        XCTAssertEqual(try Data(contentsOf: store.configURL), before)
        XCTAssertEqual(engine.config.servers, [server])
        XCTAssertTrue(engine.streamStates.isEmpty)
    }

    func testConnectionReportsEachHTTPAnswerAndDoesNotFollowRedirects() async throws {
        let target = try LoopbackHTTP()
        defer { target.stop() }
        let targetURL = try await target.start()
        let store = ConfigStore(directory: temporaryFolder())
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let engine = try Engine(store: store)
        let cases: [(Int, ConnectionResult)] = [
            (204, .ok), (401, .refused), (403, .forbidden), (307, .redirected), (503, .httpError(503))
        ]
        for (code, expected) in cases {
            let origin = try LoopbackHTTP(response: "\(code) Example\r\nLocation: \(targetURL.absoluteString)\r\nContent-Length: 0\r\n\r\n")
            defer { origin.stop() }
            let url = try await origin.start()
            let result = await engine.testConnection(ServerConfig(url: url.absoluteString, auth: .token("tk_example")), topics: [])
            XCTAssertEqual(result, expected)
            XCTAssertEqual(origin.requests.map(\.authorization), ["Bearer tk_example"])
        }
        XCTAssertTrue(target.requests.isEmpty)
        let invalid = await engine.testConnection(ServerConfig(url: "not a URL"), topics: [])
        XCTAssertEqual(invalid, .invalidURL)
    }

    func testConnectionTimesOutWaitingForHeaders() async throws {
        let origin = try LoopbackHTTP(response: nil)
        defer { origin.stop() }
        let url = try await origin.start()
        let store = ConfigStore(directory: temporaryFolder())
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let engine = try Engine(store: store)
        let start = ContinuousClock.now
        let result = await engine.testConnection(ServerConfig(url: url.absoluteString), topics: [])
        XCTAssertEqual(result, .unreachable)
        XCTAssertEqual(origin.requests.count, 1)
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - start, .seconds(9))
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(15))
    }

    private func temporaryFolder() -> URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory())
            .appendingPathComponent("connection-\(UUID().uuidString)", isDirectory: true)
    }

    func testRedirectsToAnotherPortKeepSignInAtTheOriginalPort() async throws {
        let target = try LoopbackHTTP()
        defer { target.stop() }
        let targetURL = try await target.start().appendingPathComponent("file")
        let origin = try LoopbackHTTP(response: "307 Temporary Redirect\r\nLocation: \(targetURL.absoluteString)\r\nContent-Length: 0\r\n\r\n")
        defer { origin.stop() }
        let originURL = try await origin.start()
        let server = ServerConfig(url: originURL.absoluteString, auth: .token("tk_example"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntfybar-redirect-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ConfigStore(directory: dir)
        var config = Config()
        let topic = TopicConfig(serverId: server.id, topic: "example", label: "Example")
        config.servers = [server]
        config.topics = [topic]
        try store.saveConfig(config)
        let engine = try Engine(store: store)
        engine.start()
        defer { engine.stop() }
        let deadline = Date().addingTimeInterval(5)
        while engine.streamStates[server.id] != .redirected(status: 307), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(engine.streamStates[server.id], .redirected(status: 307))
        do {
            _ = try await engine.publish(PublishRequest(topicId: topic.id, message: "Example"), rateKey: nil)
            XCTFail("Publish must report the redirect")
        } catch PublishError.http(307) {}
        XCTAssertEqual(origin.requests.map(\.authorization), ["Bearer tk_example", "Bearer tk_example"])
        XCTAssertTrue(target.requests.isEmpty)

        let redirected = NtfyAttachment(name: "clip.txt", url: originURL.appendingPathComponent("file").absoluteString)
        let text: String
        do { text = try await AttachmentFile.downloadText(redirected, server: server) }
        catch { XCTFail("Redirected text download: \(error)"); return }
        XCTAssertEqual(text, #"{"id":"ok"}"#)
        let file: URL
        do { file = try await AttachmentFile.download(redirected, server: server, to: dir) }
        catch { XCTFail("Redirected file download: \(error)"); return }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
        XCTAssertEqual(origin.requests.suffix(2).map(\.authorization), ["Bearer tk_example", "Bearer tk_example"])
        XCTAssertEqual(target.requests.map(\.authorization), [nil, nil])

        let external = NtfyAttachment(name: "external.txt", url: targetURL.absoluteString)
        do { _ = try await AttachmentFile.download(external, server: server, to: dir) }
        catch { XCTFail("Direct file download: \(error)"); return }
        XCTAssertEqual(target.requests.map(\.authorization), [nil, nil, nil])
    }
}

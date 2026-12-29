import NtfyBarCore
import XCTest

@MainActor
final class LoginTransportTests: XCTestCase {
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

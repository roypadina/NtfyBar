import Foundation
import Testing
@testable import NtfyBarCore

/// What this Mac sent is known again after a quit or a crash, however late its echo comes.
@MainActor
struct OwnEchoTests {
    private let host = uniqueHost(), topic = "ntfybar-example", topicId = UUID(), dir = tempDir()
    private let start = Date()

    private final class Clock: @unchecked Sendable { var now = Date() }
    private let clock = Clock()

    private func launch(in folder: URL? = nil) throws -> (Engine, () -> [String]) {
        let store = ConfigStore(directory: folder ?? dir)
        if !FileManager.default.fileExists(atPath: store.configURL.path) {
            var c = Config()
            c.servers = [ServerConfig(url: "https://\(host)")]
            var t = TopicConfig(serverId: c.servers[0].id, topic: topic, label: "Notes")
            t.id = topicId
            t.processMissed = true
            c.topics = [t]
            try store.saveConfig(c)
        }
        let e = try Engine(store: store, session: StubProtocol.session(), now: { [clock] in clock.now })
        var notified: [String] = []
        e.onEffects = { notified += $0.compactMap { if case let .notify(m, _) = $0 { m.ntfy.id } else { nil } } }
        return (e, { notified })
    }

    /// The server while the app is away: it takes what is sent and answers the next connection with `lines`.
    private func serve(_ lines: [String] = [], publish: @escaping @Sendable (Int) -> [StubProtocol.Step]) {
        let open = openLine(time: Int64(start.timeIntervalSince1970), topic: topic)
        StubProtocol.register(host) { req, _ in
            if req.httpMethod != "GET" { return publish(StubProtocol.requests(req.url!.host!).filter { $0.httpMethod != "GET" }.count) }
            return [.status(200), .line(open)] + lines.map { .line($0) }
        }
    }

    private func line(_ id: String, _ message: String, tag: String = "ntfybar-mac", title: String = "Demo Mac", after seconds: Int64 = 1) -> String {
        ntfyLine(id: id, time: Int64(start.timeIntervalSince1970) + seconds, topic: topic, title: title, message: message, extra: ["tags": [tag]])
    }

    private func reconnect(_ lines: [String]) async throws -> (Engine, () -> [String]) {
        serve(lines) { _ in [.status(500), .end] }
        // The files as they are now. Without `stop()` before it, it is a crash, and the first engine, alive in this process, must not share them.
        let copy = tempDir().appendingPathComponent("restarted")
        try FileManager.default.copyItem(at: dir, to: copy)
        let (e, notified) = try launch(in: copy)
        e.start()
        #expect(await eventually { e.history.count() == lines.count })
        return (e, notified)
    }

    private func sent(_ e: Engine) -> [String] { e.history.recent(limit: 50).filter(\.sent).map(\.ntfy.id).sorted() }

    @Test(arguments: [false, true]) func sentMessagesAreKnownAfterARestartAndACrash(crash: Bool) async throws {
        serve { n in [.status(200), .line(#"{"id":"own\#(n)"}"#), .end] }
        let (e, _) = try launch()
        try await e.send([.text("one"), .text("two"), .text("two")], topicId: topicId, title: "Demo Mac", tags: [], priority: 3)
        if !crash { e.stop() }
        clock.now = clock.now.addingTimeInterval(11 * 3600)  // offline over night
        let (again, notified) = try await reconnect([line("own1", "one"), line("own2", "two"), line("own3", "two"), line("theirs", "two", tag: "other-mac")])
        defer { again.stop() }
        #expect(sent(again) == ["own1", "own2", "own3"])
        #expect(await eventually { notified() == ["theirs"] })
        #expect(again.history.unreadCount() == 1)
        #expect(again.ownEchoCount == 0, "kept only until it is back")
    }

    /// The app ends while the upload runs: the server has the message, the id never arrived.
    @Test func aSendCutOffInTheMiddleIsKnownByItsWordsTagAndTime() async throws {
        serve { n in n == 1 ? [.status(200), .line(#"{"id":"own1"}"#), .end] : [.delay(30), .status(200), .end] }
        let (e, _) = try launch()
        let (id, at, title) = (topicId, host, "Demo Mac")
        let sending = Task { try await e.send([.text("one"), .text("two"), .text("three")], topicId: id, title: title, tags: [], priority: 3) }
        defer { sending.cancel() }
        #expect(await eventually { StubProtocol.requests(at).filter { $0.httpMethod == "POST" }.count == 2 })
        let (again, notified) = try await reconnect([line("own1", "one"), line("own2", "two"), line("theirs", "two", tag: "other-mac"),
                                                     line("later", "two", after: 3600), line("never", "three")])
        defer { again.stop() }
        #expect(sent(again) == ["own1", "own2"])
        #expect(await eventually { Set(notified()) == ["theirs", "later", "never"] })
    }

    /// Several files in one send, cut off in the second: both are ours, the same file from another device is not.
    @Test func filesOfOneSendAreKnownAfterACrashInTheMiddle() async throws {
        serve { n in n == 1 ? [.status(200), .line(#"{"id":"own1"}"#), .end] : [.delay(30), .status(200), .end] }
        let (e, _) = try launch()
        let folder = tempDir()
        let files = try ["a.txt", "b.txt", "c.txt"].map { name in
            let url = folder.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return Outgoing.file(url)
        }
        let (id, at) = (topicId, host)
        let sending = Task { try await e.send(files, topicId: id, title: "Demo Mac", tags: [], priority: 3) }
        defer { sending.cancel() }
        #expect(await eventually { StubProtocol.requests(at).filter { $0.httpMethod == "PUT" }.count == 2 })
        func file(_ id: String, _ name: String, tag: String = "ntfybar-mac") -> String {
            ntfyLine(id: id, time: Int64(start.timeIntervalSince1970) + 1, topic: topic, title: "Demo Mac", message: name,
                     extra: ["tags": [tag], "attachment": ["name": name, "url": "https://\(at)/file/\(id).txt", "type": "text/plain", "size": 5]])
        }
        let (again, notified) = try await reconnect([file("own1", "a.txt"), file("own2", "b.txt"), file("theirs", "b.txt", tag: "other-mac"), file("never", "c.txt")])
        defer { again.stop() }
        #expect(sent(again) == ["own1", "own2"])
        #expect(await eventually { Set(notified()) == ["theirs", "never"] })
    }

    /// No answer does not say that nothing arrived; a refusal does.
    @Test func aLostAnswerKeepsWaitingAndARefusalDoesNot() async throws {
        serve { n in n == 1 ? [.fail] : [.status(403), .end] }
        let (e, _) = try launch()
        for text in ["lost", "refused"] {
            await #expect(throws: PublishError.self) { try await e.send([.text(text)], topicId: topicId, title: "Demo Mac", tags: [], priority: 3) }
        }
        let (again, notified) = try await reconnect([line("own1", "lost"), line("theirs", "refused")])
        defer { again.stop() }
        #expect(sent(again) == ["own1"])
        #expect(await eventually { notified() == ["theirs"] })
    }

    @Test func theFileHoldsNoTextAndForgetsAfterAWeek() async throws {
        serve { _ in [.fail] }
        let (e, _) = try launch()
        await #expect(throws: PublishError.self) { try await e.send([.text("a private text")], topicId: topicId, title: "Private title", tags: [], priority: 3) }
        let url = e.store.stateURL
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("private") && !text.contains("Private") && !text.contains(topic))
        #expect(try launch().0.ownEchoCount == 1)
        clock.now = clock.now.addingTimeInterval(8 * 24 * 3600)
        #expect(try launch().0.ownEchoCount == 0)
        try Data(#"{"lastEventTime":{},"ownMessages":[7,{"id":"x"},"y"]}"#.utf8).write(to: url)
        #expect(try launch().0.ownEchoCount == 0, "an unreadable entry costs only itself")
    }
}

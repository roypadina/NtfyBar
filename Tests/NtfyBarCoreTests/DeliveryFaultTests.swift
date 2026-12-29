import Foundation
import Testing
@testable import NtfyBarCore

@MainActor
struct DeliveryFaultTests {
    let host = uniqueHost()
    let topic = "ntfybar-tests"
    let topicId = UUID()
    let time = Int64(Date().timeIntervalSince1970)

    private func makeEngine(retention: Int = 50, processingMissed: Bool = false) throws -> (Engine, EffectLog) {
        try makeQAEngine(dir: tempDir(), host: host, topic: topic, topicId: topicId, configure: {
            $0.topics[0].processMissed = processingMissed
            $0.topics[0].retention.count = retention
            $0.topics[0].copyToClipboard = true
        })
    }

    @Test func idleTerminationNeedsNoWait() throws {
        let (engine, _) = try makeEngine()
        #expect(!engine.beginTermination())
    }

    @Test func terminationDrainsQueuedWorkAndKeepsStreamsStopped() async throws {
        let release = Flag()
        StubProtocol.register(host) { [topic, time] request, _ in
            if request.httpMethod == "POST" { return [.until { release.value }, .status(200), .end] }
            return [.status(200), .line(openLine(time: time, topic: topic)),
                    .line(ntfyLine(id: "saved", time: time, topic: topic))]
        }
        let (engine, log) = try makeEngine()
        engine.start()
        defer { engine.stop() }
        try #require(await eventually { log.notified == ["saved"] })

        engine.enqueuePublish(PublishRequest(topicId: topicId, message: "rule"), rateKey: "rules")
        engine.publish(pluginId: "com.example.sender", PublishRequest(topicId: topicId, message: "plugin"))
        let sending = Task { try await engine.send([.text("one"), .text("two")], topicId: topicId, title: nil, tags: [], priority: 3) }
        try #require(await eventually { StubProtocol.requests(host).filter { $0.httpMethod == "POST" }.count == 3 })

        var jobs = 0
        for _ in 0..<2 {
            engine.commands.enqueue(.init(topicId: topicId, run: {
                while !release.value { try? await Task.sleep(for: .milliseconds(10)) }
                return CommandResult(exitCode: 0, timedOut: false, stdout: "", stderr: "")
            }, onDone: { _ in jobs += 1 }))
        }
        var attachmentFinished = false
        engine.performPending {
            _ = await eventually { release.value }
            attachmentFinished = true
        }
        #expect(engine.beginTermination())
        let serverId = engine.config.servers[0].id
        #expect(engine.store.loadState().lastEventTime[serverId.uuidString] == time)
        try engine.update { $0.topics[0].topic = "ntfybar-edited" }

        var finished = false
        let termination = Task {
            await engine.finishTermination(timeout: .seconds(2))
            finished = true
        }
        try await Task.sleep(for: .milliseconds(80))
        #expect(!finished)
        release.set()
        await termination.value
        #expect(try await sending.value == 2)
        #expect(jobs == 2 && attachmentFinished)
        #expect(StubProtocol.requests(host).filter { $0.httpMethod == "POST" }.count == 4)
        #expect(StubProtocol.requests(host).filter { $0.httpMethod == "GET" }.count == 1)
    }

    @Test func terminationDeadlineHandlesPendingTextAsAFileOnce() async throws {
        let clipHost = host
        let release = Flag()
        StubProtocol.register(host) { [topic, time] request, _ in
            if request.url?.path == "/clip.txt" {
                return [.until { release.value }, .status(200), .data(Data("late text".utf8)), .end]
            }
            return [.status(200), .line(openLine(time: time, topic: topic)),
                    .line(ntfyLine(id: "clip", time: time, topic: topic, message: "file", extra: [
                        "attachment": ["name": "clip.txt", "type": "text/plain", "size": 9, "url": "https://\(clipHost)/clip.txt"]
                    ]))]
        }
        let (engine, log) = try makeEngine()
        try engine.update { $0.topics[0].downloadAttachments = true }
        defer { engine.stop() }
        try #require(await eventually { StubProtocol.requests(host).contains { $0.url?.path == "/clip.txt" } })
        #expect(log.notified.isEmpty)
        #expect(engine.beginTermination())
        let start = ContinuousClock.now
        await engine.finishTermination(timeout: .milliseconds(40))
        #expect(ContinuousClock.now - start < .seconds(1))
        #expect(log.notified == ["clip"])
        #expect(log.all.contains { if case let .attachment(m, _) = $0 { m.ntfy.attachment?.name == "clip.txt" } else { false } })
        release.set()
        try await Task.sleep(for: .milliseconds(60))
        #expect(log.notified == ["clip"])
    }

    @Test func workStartedByTheFallbackIsWaitedForToo() async throws {
        let clipHost = host
        StubProtocol.register(host) { [topic, time] request, _ in
            if request.url?.path == "/clip.txt" { return [.delay(3), .end] }
            return [.status(200), .line(openLine(time: time, topic: topic)),
                    .line(ntfyLine(id: "clip", time: time, topic: topic, message: "file", extra: [
                        "attachment": ["name": "clip.txt", "type": "text/plain", "size": 9, "url": "https://\(clipHost)/clip.txt"]
                    ]))]
        }
        let (engine, _) = try makeEngine()
        defer { engine.stop() }
        var finished = false
        engine.onEffects = { _ in
            engine.performPending {
                try? await Task.sleep(for: .milliseconds(80))
                finished = true
            }
        }
        engine.start()
        try #require(await eventually { StubProtocol.requests(host).contains { $0.url?.path == "/clip.txt" } })
        #expect(engine.beginTermination())
        await engine.finishTermination(timeout: .milliseconds(800))
        #expect(finished)
    }

    @Test func lateTextCannotReplaceNewerAutomaticCopy() async throws {
        let clipHost = host
        let release = Flag()
        StubProtocol.register(host) { [topic, time] request, _ in
            if request.url?.path == "/clip.txt" {
                return [.until { release.value }, .status(200), .data(Data("older text".utf8)), .end]
            }
            return [.status(200), .line(openLine(time: time, topic: topic)),
                    .line(ntfyLine(id: "older", time: time, topic: topic, extra: [
                        "attachment": ["name": "clip.txt", "type": "text/plain", "size": 10, "url": "https://\(clipHost)/clip.txt"]
                    ])),
                    .line(ntfyLine(id: "newer", time: time, topic: topic, message: "newer text"))]
        }
        let (engine, log) = try makeEngine()
        engine.start()
        defer { engine.stop() }
        try #require(await eventually { log.copies == ["newer text"] })
        release.set()
        try #require(await eventually { log.notified.contains("older") })
        #expect(log.copies == ["newer text"])
    }

    @Test func publishWithoutIDStillRecognizesItsEcho() async throws {
        let release = Flag()
        StubProtocol.register(host) { [topic, time] request, _ in
            if request.httpMethod == "POST" { return [.status(200), .end] }
            return [.status(200), .line(openLine(time: time, topic: topic)), .until { release.value },
                    .line(ntfyLine(id: "echo1", time: time, topic: topic, message: "sent")),
                    .line(ntfyLine(id: "echo2", time: time, topic: topic, message: "sent"))]
        }
        let (engine, log) = try makeEngine()
        engine.start()
        defer { engine.stop() }
        for _ in 0..<2 {
            let id = try await engine.publish(PublishRequest(topicId: topicId, message: "sent"), rateKey: "rules")
            #expect(id == nil)
        }
        release.set()
        try #require(await eventually { engine.history.count() == 2 })
        #expect(log.copies.isEmpty)
        #expect(engine.history.unreadCount() == 0)
    }

    @Test func retentionDoesNotProcessReplayedMessagesTwice() async throws {
        let messages = [("first", time), ("second", time)]
        StubProtocol.register(host) { [topic, time] request, attempt in
            let open: [StubProtocol.Step] = [.status(200), .line(openLine(time: time, topic: topic))]
            if attempt == 0 {
                return open + messages.map { .line(ntfyLine(id: $0.0, time: $0.1, topic: topic, message: $0.0)) }
            }
            return open + replay(request, topic: topic, messages)
                + [.line(ntfyLine(id: "sentinel", time: time + 1, topic: topic, message: "sentinel"))]
        }
        let (engine, log) = try makeEngine(retention: 1, processingMissed: true)
        engine.start()
        defer { engine.stop() }
        try #require(await eventually { log.copies == ["first", "second"] })
        engine.reconnectAll()
        try #require(await eventually { log.copies.last == "sentinel" })
        #expect(StubProtocol.requests(host)[safe: 1].flatMap(since) == time)
        #expect(log.copies == ["first", "second", "sentinel"])
    }
}

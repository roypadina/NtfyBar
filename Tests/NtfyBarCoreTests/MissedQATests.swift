import XCTest
@testable import NtfyBarCore

/// M — messages missed during a reconnect gap, on a clipboard-only topic with processMissed off.
@MainActor
final class MissedQATests: QACase {
    let host = uniqueHost()
    let topic = "ntfybar-\(UUID().uuidString.prefix(10).lowercased())"
    let topicId = UUID()
    let t0 = Int64(Date().timeIntervalSince1970) - 1000

    private func clipboardOnlyEngine() throws -> (Engine, EffectLog) {
        try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, cursor: t0, configure: { c in
            let off = Dictionary(uniqueKeysWithValues: (1...5).map { (String($0), AlertBand(show: .nothing)) })
            c.topics[0].alerts = off
            c.topics[0].copyToClipboard = true
            c.topics[0].processMissed = false
        })
    }

    /// M-01 (PD-1): the clipboard-only topic still gets a "missed" notice; no copy of the stale message.
    func test_M01_clipboardOnlyTopicGetsMissedSummary() async throws {
        StubProtocol.register(host) { [topic, t0] _, _ in
            [.status(200), .line(openLine(time: t0 + 700, topic: topic)),
             .line(ntfyLine(id: "qa-m", time: t0 + 100, topic: topic, message: "qa-m body"))]
        }
        let (e, log) = try clipboardOnlyEngine()
        e.start()
        defer { e.stop() }
        let stored = await eventually { e.history.message(topicId: self.topicId, id: "qa-m") != nil }
        XCTAssertTrue(stored, "HARNESS: qa-m not stored")
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(log.copies.isEmpty, "stale qa-m must not be copied, got \(log.copies)")
        let summaries = log.summaries
        XCTAssertEqual(summaries, [1], "one missed-messages summary for the topic")
    }

    /// M-02 (PD-1 window, 300 s): a message 300 s before the reconnect's open is live; one 301 s before is missed.
    func test_M02_messageInsideGraceWindowIsCopiedOutsideIsNot() async throws {
        StubProtocol.register(host) { [topic, t0] _, _ in
            [.status(200), .line(openLine(time: t0 + 400, topic: topic)),
             .line(ntfyLine(id: "qa-o", time: t0 + 99, topic: topic, message: "qa-o body")),
             .line(ntfyLine(id: "qa-g", time: t0 + 100, topic: topic, message: "qa-g body"))]
        }
        let (e, log) = try clipboardOnlyEngine()
        e.start()
        defer { e.stop() }
        let stored = await eventually {
            e.history.message(topicId: self.topicId, id: "qa-o") != nil && e.history.message(topicId: self.topicId, id: "qa-g") != nil
        }
        XCTAssertTrue(stored, "HARNESS: qa-o / qa-g not stored")
        try await Task.sleep(for: .milliseconds(700))
        let copies = log.copies, summaries = log.summaries
        XCTAssertEqual(copies, ["qa-g body"], "qa-g (300 s before open) must be copied as live; qa-o (301 s) must not")
        XCTAssertEqual(summaries, [1], "only qa-o is counted as missed")
        XCTAssertEqual(e.history.message(topicId: topicId, id: "qa-g")?.isCatchUp, false)
        XCTAssertEqual(e.history.message(topicId: topicId, id: "qa-o")?.isCatchUp, true)
    }

    /// M-03 (PD-1): a topic with no effect at all stays silent about missed messages.
    func test_M03_noEffectTopicStaysSilent() async throws {
        StubProtocol.register(host) { [topic, t0] _, _ in
            [.status(200), .line(openLine(time: t0 + 700, topic: topic)),
             .line(ntfyLine(id: "qa-s", time: t0 + 100, topic: topic))]
        }
        let (e, log) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, cursor: t0, configure: { c in
            c.topics[0].alerts = Dictionary(uniqueKeysWithValues: (1...5).map { (String($0), AlertBand(show: .nothing)) })
            c.topics[0].copyToClipboard = false
            c.topics[0].downloadAttachments = false
            c.topics[0].command = CommandSettings(command: "   ")
            c.topics[0].processMissed = false
        })
        e.start()
        defer { e.stop() }
        let stored = await eventually { e.history.message(topicId: self.topicId, id: "qa-s") != nil }
        XCTAssertTrue(stored, "HARNESS: qa-s not stored")
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(log.summaries.isEmpty, "no-effect topic must not get a summary, got \(log.summaries)")
        XCTAssertTrue(log.all.isEmpty, "no-effect topic must produce no effect, got \(log.all)")
    }

    /// M-04 (PD-1): a new topic's first connection reports cached messages as missed; later ones get the live window.
    func test_M04_newTopicFirstConnectionThenLiveWindow() async throws {
        let topicB = "ntfybar-b-\(UUID().uuidString.prefix(10).lowercased())"
        let bId = UUID()
        let gate = Flag()
        StubProtocol.register(host) { [topic, topicB, t0] request, attempt in
            switch attempt {
            case 0: return [.status(200), .line(openLine(time: t0 + 50, topic: topic))]
            case 1: return [.status(200), .line(openLine(time: t0 + 100, topic: topic)),
                            .line(ntfyLine(id: "qa-b1", time: t0 + 90, topic: topicB, message: "qa-b1 body")),
                            .until { gate.value }, .end]
            case 2: return [.status(200), .line(openLine(time: t0 + 200, topic: topic))]
                            + replay(request, topic: topicB, [("qa-b1", t0 + 90)])
                            + [.line(ntfyLine(id: "qa-b2", time: t0 + 190, topic: topicB, message: "qa-b2 body"))]
            default: return [.status(200), .line(openLine(time: t0 + 300, topic: topic))]
            }
        }
        let (e, log) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, cursor: t0)
        e.start()
        defer { e.stop() }
        let up = await eventually { StubProtocol.requests(self.host).count == 1 && e.streamStates.values.first == .connected }
        XCTAssertTrue(up, "HARNESS: request 1 / connected missing")
        try e.update { c in
            var b = TopicConfig(id: bId, serverId: c.servers[0].id, topic: topicB, label: "B")
            b.copyToClipboard = true
            b.processMissed = false
            c.topics.append(b)
        }
        let second = await eventually { StubProtocol.requests(self.host).count >= 2 }
        XCTAssertTrue(second, "HARNESS: no rebuilt stream")
        let req = StubProtocol.requests(host)[safe: 1]
        XCTAssertEqual(req?.url?.path.contains(topicB), true, "HARNESS: request 2 has B in its path")
        XCTAssertEqual(req.flatMap(since), t0, "HARNESS: request 2 since == t0")
        let b1 = await eventually { e.history.message(topicId: bId, id: "qa-b1") != nil }
        XCTAssertTrue(b1, "HARNESS: qa-b1 not stored")
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(log.notified.contains("qa-b1"), "(a) qa-b1 must be missed, not notified live")
        XCTAssertTrue(log.copies.isEmpty, "(a) qa-b1 must not be copied, got \(log.copies)")
        XCTAssertEqual(log.summaries, [1], "(a) one missed-notice for the new topic")
        gate.set()
        let b2 = await eventually { e.history.message(topicId: bId, id: "qa-b2") != nil }
        XCTAssertTrue(b2, "HARNESS: qa-b2 not stored")
        try await Task.sleep(for: .milliseconds(700))
        let b2Notified = log.notified.filter { $0 == "qa-b2" }.count, copies = log.copies
        XCTAssertEqual(b2Notified, 1, "(b) qa-b2 notified exactly once")
        XCTAssertEqual(copies, ["qa-b2 body"], "(b) qa-b2 copied as live")
    }
}

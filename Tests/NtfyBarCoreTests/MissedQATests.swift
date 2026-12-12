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
        knownBug("M-01", "PD-1 open") {
            XCTAssertEqual(summaries, [1], "one missed-messages summary for the topic")
        }
    }

    /// M-02 (PD-1 grace window): a message 20 s before the reconnect's open is handled as live.
    func test_M02_messageInsideGraceWindowIsCopied() async throws {
        StubProtocol.register(host) { [topic, t0] _, _ in
            [.status(200), .line(openLine(time: t0 + 100, topic: topic)),
             .line(ntfyLine(id: "qa-g", time: t0 + 80, topic: topic, message: "qa-g body"))]
        }
        let (e, log) = try clipboardOnlyEngine()
        e.start()
        defer { e.stop() }
        let stored = await eventually { e.history.message(topicId: self.topicId, id: "qa-g") != nil }
        XCTAssertTrue(stored, "HARNESS: qa-g not stored")
        try await Task.sleep(for: .milliseconds(700))
        let copies = log.copies, summaries = log.summaries
        knownBug("M-02", "PD-1 open") {
            XCTAssertEqual(copies, ["qa-g body"], "qa-g must be copied as live")
            XCTAssertTrue(summaries.isEmpty, "qa-g must not be counted in a missed summary, got \(summaries)")
        }
    }
}

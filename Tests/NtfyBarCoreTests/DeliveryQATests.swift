import XCTest
@testable import NtfyBarCore

@MainActor
final class DeliveryQATests: QACase {
    let host = uniqueHost()
    let topic = "ntfybar-\(UUID().uuidString.prefix(10).lowercased())"
    let topicId = UUID()
    let t0 = Int64(Date().timeIntervalSince1970) - 1000

    /// D-01: a message whose insert failed once is fetched again and stored on the next connection.
    func test_D01_failedInsertIsRefetchedOnNextConnection() async throws {
        let healed = Flag()
        StubProtocol.register(host) { [topic, t0] request, attempt in
            if attempt == 0 {
                return [.status(200), .line(openLine(time: t0, topic: topic)),
                        .line(ntfyLine(id: "qa-a", time: t0 + 1, topic: topic)), .delay(0.05), .end]
            }
            return [.status(200), .line(openLine(time: t0 + 30, topic: topic)), .until { healed.value }]
                + replay(request, topic: topic, [("qa-a", t0 + 1)])
                + [.line(ntfyLine(id: "qa-z", time: t0 + 30, topic: topic))]
        }
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, cursor: t0 - 10)
        let fault = HistoryFault(e.store)
        fault.failInserts(id: "qa-a")
        if e.history.insert(makeMessage(topicId: topicId, id: "qa-a", time: t0 + 1)) != .failed {
            XCTFail("HARNESS: trigger did not fail the insert")
        }
        e.start()
        defer { e.stop() }
        let second = await eventually { StubProtocol.requests(self.host).count >= 2 }
        XCTAssertTrue(second, "HARNESS: no second connection")
        fault.heal()
        healed.set()
        let stored = await eventually { e.history.count() == 2 }
        let sinceValue = StubProtocol.requests(host)[safe: 1].flatMap(since)
        XCTAssertLessThanOrEqual(sinceValue ?? .max, t0 + 1, "reconnect must ask since <= the failed message's time")
        XCTAssertTrue(stored, "qa-a and qa-z stored once (count == 2), got \(e.history.count())")
    }
}

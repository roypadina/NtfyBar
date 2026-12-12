import XCTest
@testable import NtfyBarCore

@MainActor
final class ReconnectQATests: QACase {
    let host = uniqueHost()
    let topic = "ntfybar-\(UUID().uuidString.prefix(10).lowercased())"
    let topicId = UUID()

    /// R-01: a burst of network-change/wake calls never causes a reconnect storm.
    func test_R01_reconnectBurstIsThrottled() async throws {
        StubProtocol.register(host) { [topic] _, _ in [.status(200), .line(openLine(time: 1, topic: topic))] }
        let clock = QAClock()
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, now: { clock.now })
        e.start()
        defer { e.stop() }
        let up = await eventually { StubProtocol.requests(self.host).count == 1 && e.streamStates.values.first == .connected }
        XCTAssertTrue(up, "HARNESS: request 1 / connected missing")
        for _ in 0..<5 {
            clock.advance(by: 0.1)
            e.reconnectAll()
        }
        try await Task.sleep(for: .seconds(2.5))
        let n = StubProtocol.requests(host).count
        XCTAssertTrue((2...3).contains(n), "burst of 5 calls inside 1 s: expected 2-3 requests, got \(n)")
    }
}

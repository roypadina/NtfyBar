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

    /// R-02: a second network change within 1 s must still end on a connection opened after it.
    func test_R02_secondChangeInsideThrottleIsHonoured() async throws {
        StubProtocol.register(host) { [topic] _, _ in [.status(200), .line(openLine(time: 1, topic: topic))] }
        let clock = QAClock()
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, now: { clock.now })
        e.start()
        defer { e.stop() }
        let up = await eventually { StubProtocol.requests(self.host).count == 1 && e.streamStates.values.first == .connected }
        XCTAssertTrue(up, "HARNESS: request 1 / connected missing")
        e.reconnectAll()
        let second = await eventually { StubProtocol.requests(self.host).count >= 2 }
        if !second { XCTFail("HARNESS: first reconnect missing") }
        clock.advance(by: 0.1)
        e.reconnectAll()
        let third = await eventually(timeout: 3) { StubProtocol.requests(self.host).count >= 3 }
        XCTAssertTrue(third, "second change inside 1 s produced no new connection")
        // the trailing slot must be freed: a second burst gets its own trailing reconnect
        clock.advance(by: 0.1)
        e.reconnectAll()
        let fourth = await eventually(timeout: 3) { StubProtocol.requests(self.host).count >= 4 }
        XCTAssertTrue(fourth, "a throttled call after a fired trailing reconnect was dropped")
    }

    /// R-05: a single call reconnects exactly once (no trailing reconnect without a throttled call).
    func test_R05_singleCallReconnectsOnce() async throws {
        StubProtocol.register(host) { [topic] _, _ in [.status(200), .line(openLine(time: 1, topic: topic))] }
        let clock = QAClock()
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, now: { clock.now })
        e.start()
        defer { e.stop() }
        let up = await eventually { StubProtocol.requests(self.host).count == 1 && e.streamStates.values.first == .connected }
        XCTAssertTrue(up, "HARNESS: request 1 / connected missing")
        e.reconnectAll()
        try await Task.sleep(for: .seconds(1.5))
        let n = StubProtocol.requests(host).count
        XCTAssertEqual(n, 2, "one call: expected exactly 2 requests, got \(n)")
    }

    /// R-06: a direct reconnect after the window cancels a pending trailing reconnect.
    func test_R06_directCallCancelsPendingTrailing() async throws {
        StubProtocol.register(host) { [topic] _, _ in [.status(200), .line(openLine(time: 1, topic: topic))] }
        let clock = QAClock()
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, now: { clock.now })
        e.start()
        defer { e.stop() }
        let up = await eventually { StubProtocol.requests(self.host).count == 1 && e.streamStates.values.first == .connected }
        XCTAssertTrue(up, "HARNESS: request 1 / connected missing")
        e.reconnectAll()
        let second = await eventually { StubProtocol.requests(self.host).count >= 2 }
        if !second { XCTFail("HARNESS: first reconnect missing") }
        clock.advance(by: 0.1)
        e.reconnectAll()  // throttled: schedules the trailing reconnect
        clock.advance(by: 1.5)
        e.reconnectAll()  // outside the window: direct, must cancel the trailing one
        try await Task.sleep(for: .seconds(1.5))
        let n = StubProtocol.requests(host).count
        XCTAssertEqual(n, 3, "direct call must cancel the pending trailing reconnect: expected 3 requests, got \(n)")
    }

    /// R-03: path monitor ignores the first update and unsatisfied ones; a later satisfied one reconnects.
    func test_R03_pathUpdatesReconnectOnlyWhenSatisfiedAfterFirst() async throws {
        StubProtocol.register(host) { [topic] _, _ in [.status(200), .line(openLine(time: 1, topic: topic))] }
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId)
        e.start()
        defer { e.stop() }
        let up = await eventually { StubProtocol.requests(self.host).count == 1 && e.streamStates.values.first == .connected }
        XCTAssertTrue(up, "HARNESS: request 1 / connected missing")
        e.pathChanged(satisfied: true)
        e.pathChanged(satisfied: false)
        e.pathChanged(satisfied: true)
        let second = await eventually { StubProtocol.requests(self.host).count >= 2 }
        XCTAssertTrue(second, "satisfied update after the first must reconnect")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(StubProtocol.requests(host).count, 2, "first and unsatisfied updates must not reconnect")
    }

    /// R-04 (PD-2): a transient 401 recovers on the next wake or network change, with no retry loop.
    func test_R04_transient401RecoversOnReconnectAll() async throws {
        StubProtocol.register(host) { [topic] _, attempt in
            attempt == 0 ? [.status(401), .end] : [.status(200), .line(openLine(time: 1, topic: topic))]
        }
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId)
        e.start()
        defer { e.stop() }
        let failed = await eventually { e.streamStates.values.first == .authFailed(status: 401) }
        XCTAssertTrue(failed, "HARNESS: .authFailed(401) not reached")
        e.reconnectAll()
        let second = await eventually(timeout: 2) { StubProtocol.requests(self.host).count >= 2 }
        let connected = await eventually(timeout: 2) { e.streamStates.values.first == .connected }
        try await Task.sleep(for: .milliseconds(500))
        let n = StubProtocol.requests(host).count
        knownBug("R-04", "PD-2 open") {
            XCTAssertTrue(second, "reconnectAll after a 401 sent no request")
            XCTAssertTrue(connected, "stream did not reach .connected")
            XCTAssertEqual(n, 2, "exactly one request per event, no retry loop")
        }
    }
}

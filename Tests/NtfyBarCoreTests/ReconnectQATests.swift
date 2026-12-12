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
        XCTAssertTrue(second, "reconnectAll after a 401 sent no request")
        XCTAssertTrue(connected, "stream did not reach .connected")
        XCTAssertEqual(n, 2, "exactly one request per event, no retry loop")
    }

    /// R-07 (PD-2 retry budget): a 401-stopped stream retries at most 5 times per 10 min.
    func test_R07_authFailedRetriesAreBudgeted() async throws {
        StubProtocol.register(host) { _, _ in [.status(401), .end] }
        let clock = QAClock()
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, now: { clock.now })
        e.start()
        defer { e.stop() }
        let failed = await eventually { StubProtocol.requests(self.host).count == 1 && e.streamStates.values.first == .authFailed(status: 401) }
        XCTAssertTrue(failed, "HARNESS: request 1 / .authFailed(401) missing")
        var sent: [Bool] = []
        for _ in 1...6 {
            let before = StubProtocol.requests(host).count
            clock.advance(by: 2)
            e.reconnectAll()
            // the new request AND a fresh .authFailed: the stale one right after the call does not count
            sent.append(await eventually(timeout: 0.5) {
                StubProtocol.requests(self.host).count == before + 1 && e.streamStates.values.first == .authFailed(status: 401)
            })
        }
        let afterSix = StubProtocol.requests(host).count
        clock.advance(by: 600)
        e.reconnectAll()
        let seventh = await eventually(timeout: 0.5) { StubProtocol.requests(self.host).count == afterSix + 1 }
        XCTAssertEqual(sent, [true, true, true, true, true, false], "5 retries, then the budget stops the 6th")
        XCTAssertEqual(afterSix, 6, "1 initial + 5 retries")
        XCTAssertTrue(seventh, "after 600 s the budget is free again")
        XCTAssertEqual(e.streamStates.values.first, .authFailed(status: 401))
    }

    /// R-07b: a wake or network change while a slow 401 retry is in flight still uses the budget.
    func test_R07b_slowRetryStillUsesTheBudget() async throws {
        StubProtocol.register(host) { _, _ in [.delay(0.5), .status(401), .end] }
        let clock = QAClock()
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, now: { clock.now })
        e.start()
        defer { e.stop() }
        let failed = await eventually { StubProtocol.requests(self.host).count == 1 && e.streamStates.values.first == .authFailed(status: 401) }
        XCTAssertTrue(failed, "HARNESS: request 1 / .authFailed(401) missing")
        for k in 1...6 {
            clock.advance(by: 2)
            e.reconnectAll()
            // wait only for the request (the retry is in flight, .connecting): never for .authFailed, which
            // is still the old state right after the call and would let call k+1 meet a stale terminal state
            if k < 6 {
                let sent = await eventually(timeout: 2) { StubProtocol.requests(self.host).count == k + 1 }
                XCTAssertTrue(sent, "HARNESS: call \(k) sent no request")
            }
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(StubProtocol.requests(host).count, 6, "1 initial + 5 budgeted retries, even while each retry is in flight")
        let end = await eventually { e.streamStates.values.first == .authFailed(status: 401) }
        XCTAssertTrue(end, "stream did not end in .authFailed(401)")
    }

    /// R-08: the retry budget never limits a healthy stream.
    func test_R08_healthyStreamAlwaysReconnects() async throws {
        StubProtocol.register(host) { [topic] _, _ in [.status(200), .line(openLine(time: 1, topic: topic))] }
        let clock = QAClock()
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, now: { clock.now })
        e.start()
        defer { e.stop() }
        let up = await eventually { StubProtocol.requests(self.host).count == 1 && e.streamStates.values.first == .connected }
        XCTAssertTrue(up, "HARNESS: request 1 / connected missing")
        for k in 1...7 {
            clock.advance(by: 2)
            e.reconnectAll()
            let ok = await eventually { StubProtocol.requests(self.host).count == k + 1 && e.streamStates.values.first == .connected }
            XCTAssertTrue(ok, "reconnect \(k) did not produce request \(k + 1) and .connected")
        }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(StubProtocol.requests(host).count, 8, "7 calls on a healthy stream: 8 requests, never fewer")
    }

    /// R-09: a stream that recovered from a 401 is a normal stream again, not budgeted.
    func test_R09_recoveredStreamIsNotBudgeted() async throws {
        StubProtocol.register(host) { [topic] _, attempt in
            attempt == 0 ? [.status(401), .end] : [.status(200), .line(openLine(time: 1, topic: topic))]
        }
        let clock = QAClock()
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, now: { clock.now })
        e.start()
        defer { e.stop() }
        let failed = await eventually { StubProtocol.requests(self.host).count == 1 && e.streamStates.values.first == .authFailed(status: 401) }
        XCTAssertTrue(failed, "HARNESS: request 1 / .authFailed(401) missing")
        clock.advance(by: 2)
        e.reconnectAll()
        let back = await eventually { StubProtocol.requests(self.host).count == 2 && e.streamStates.values.first == .connected }
        XCTAssertTrue(back, "HARNESS: recovery request 2 / .connected missing")
        for k in 1...7 {
            clock.advance(by: 2)
            e.reconnectAll()
            let ok = await eventually(timeout: 2) { StubProtocol.requests(self.host).count == k + 2 && e.streamStates.values.first == .connected }
            XCTAssertTrue(ok, "reconnect \(k) after recovery did not produce request \(k + 2) and .connected")
        }
        XCTAssertEqual(StubProtocol.requests(host).count, 9, "1 failed + 1 recovery + 7 healthy reconnects")
    }
}

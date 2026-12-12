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

    /// D-02: the cursor must not jump past a failed message because a later one stored fine.
    func test_D02_cursorDoesNotSkipFailedMessage() async throws {
        let healed = Flag()
        let all: [(id: String, time: Int64)] = [("qa-a", t0 + 1), ("qa-b", t0 + 5)]
        StubProtocol.register(host) { [topic, t0] request, attempt in
            if attempt == 0 {
                return [.status(200), .line(openLine(time: t0, topic: topic)),
                        .line(ntfyLine(id: "qa-a", time: t0 + 1, topic: topic)),
                        .line(ntfyLine(id: "qa-b", time: t0 + 5, topic: topic)), .delay(0.05), .end]
            }
            return [.status(200), .line(openLine(time: t0 + 30, topic: topic)), .until { healed.value }]
                + replay(request, topic: topic, all)
                + [.line(ntfyLine(id: "qa-z", time: t0 + 30, topic: topic))]
        }
        let (e, log) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, cursor: t0 - 10)
        let fault = HistoryFault(e.store)
        fault.failInserts(id: "qa-a")
        if e.history.insert(makeMessage(topicId: topicId, id: "qa-a", time: t0 + 1)) != .failed {
            XCTFail("HARNESS: trigger did not fail the insert")
        }
        e.start()
        defer { e.stop() }
        let second = await eventually { StubProtocol.requests(self.host).count >= 2 }
        XCTAssertTrue(second, "HARNESS: no second connection")
        let bStored = await eventually { e.history.message(topicId: self.topicId, id: "qa-b") != nil }
        XCTAssertTrue(bStored, "HARNESS: qa-b not stored")
        XCTAssertNil(e.history.message(topicId: topicId, id: "qa-a"), "HARNESS: qa-a was stored, trigger did not bite")
        fault.heal()
        healed.set()
        let zStored = await eventually { e.history.message(topicId: self.topicId, id: "qa-z") != nil }
        XCTAssertTrue(zStored, "HARNESS: qa-z not stored")
        let sinceValue = StubProtocol.requests(host)[safe: 1].flatMap(since)
        let aStored = e.history.message(topicId: topicId, id: "qa-a") != nil
        XCTAssertLessThanOrEqual(sinceValue ?? .max, t0 + 1, "reconnect must ask since <= the failed message's time")
        XCTAssertTrue(aStored, "qa-a must be refetched and stored")
        XCTAssertEqual(log.notified.filter { $0 == "qa-b" }.count, 1, "qa-b notifies exactly once")
    }

    /// D-03: with no cursor yet, a failed insert must still be refetched.
    func test_D03_failedInsertWithNoCursorIsRefetched() async throws {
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
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId)
        let fault = HistoryFault(e.store)
        fault.failInserts(id: "qa-a")
        if e.history.insert(makeMessage(topicId: topicId, id: "qa-a", time: t0 + 1)) != .failed {
            XCTFail("HARNESS: trigger did not fail the insert")
        }
        e.start()
        defer { e.stop() }
        let second = await eventually { StubProtocol.requests(self.host).count >= 2 }
        XCTAssertTrue(second, "HARNESS: no second connection")
        XCTAssertNil(e.history.message(topicId: topicId, id: "qa-a"), "HARNESS: qa-a was stored, trigger did not bite")
        fault.heal()
        healed.set()
        let zStored = await eventually { e.history.message(topicId: self.topicId, id: "qa-z") != nil }
        XCTAssertTrue(zStored, "HARNESS: qa-z not stored")
        let sinceValue = StubProtocol.requests(host)[safe: 1].flatMap(since)
        let aStored = e.history.message(topicId: topicId, id: "qa-a") != nil
        XCTAssertLessThanOrEqual(sinceValue ?? .max, t0 + 1, "request 2 must carry since <= the failed message's time")
        XCTAssertTrue(aStored, "qa-a must be refetched and stored")
    }

    /// Shared D-02 shape for D-05/D-06: cursor t0-10, `qa-a` fails, `qa-b` stores, connection ends.
    private func failedThenStoredServer(third: Bool, healed: Flag) {
        let all: [(id: String, time: Int64)] = [("qa-a", t0 + 1), ("qa-b", t0 + 5)]
        StubProtocol.register(host) { [topic, t0] request, attempt in
            switch attempt {
            case 0:
                return [.status(200), .line(openLine(time: t0, topic: topic)),
                        .line(ntfyLine(id: "qa-a", time: t0 + 1, topic: topic)),
                        .line(ntfyLine(id: "qa-b", time: t0 + 5, topic: topic)), .delay(0.05), .end]
            case 1:
                return [.status(200), .line(openLine(time: t0 + 30, topic: topic)), .until { healed.value }]
                    + replay(request, topic: topic, all)
                    + [.line(ntfyLine(id: "qa-z", time: t0 + 30, topic: topic))]
                    + (third ? [.delay(0.1), .end] : [])
            default:
                return [.status(200), .line(openLine(time: t0 + 40, topic: topic))]
            }
        }
    }

    /// D-05: the cursor hold ends after the refetch: the next connect asks since = the last stored message.
    func test_D05_holdEndsAfterRefetch() async throws {
        let healed = Flag()
        failedThenStoredServer(third: true, healed: healed)
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, cursor: t0 - 10)
        let fault = HistoryFault(e.store)
        fault.failInserts(id: "qa-a")
        e.start()
        defer { e.stop() }
        let second = await eventually { StubProtocol.requests(self.host).count >= 2 }
        XCTAssertTrue(second, "HARNESS: no second connection")
        fault.heal()
        healed.set()
        let third = await eventually { StubProtocol.requests(self.host).count >= 3 }
        XCTAssertTrue(third, "HARNESS: no third connection")
        XCTAssertNotNil(e.history.message(topicId: topicId, id: "qa-a"), "HARNESS: qa-a not refetched")
        XCTAssertEqual(StubProtocol.requests(host)[safe: 2].flatMap(since), t0 + 30, "hold must end: request 3 asks since = last stored")
        e.saveState()
        let key = e.config.servers[0].id.uuidString
        XCTAssertEqual(e.store.loadState().lastEventTime[key], t0 + 30)
    }

    /// D-06: the saved cursor never passes a message whose insert failed.
    func test_D06_diskCursorNeverPassesFailedMessage() async throws {
        let healed = Flag()
        failedThenStoredServer(third: false, healed: healed)
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, cursor: t0 - 10)
        let fault = HistoryFault(e.store)
        fault.failInserts(id: "qa-a")
        e.start()
        defer { e.stop() }
        let second = await eventually { StubProtocol.requests(self.host).count >= 2 }
        XCTAssertTrue(second, "HARNESS: no second connection")
        let bStored = await eventually { e.history.message(topicId: self.topicId, id: "qa-b") != nil }
        XCTAssertTrue(bStored, "HARNESS: qa-b not stored")
        e.saveState()
        let key = e.config.servers[0].id.uuidString
        XCTAssertEqual(e.store.loadState().lastEventTime[key], t0 - 10, "disk cursor must stay below the failed message")
        fault.heal()
        healed.set()
    }

    /// D-07: a config edit that rebuilds the stream keeps the held cursor (no cursor yet, failed insert).
    func test_D07_holdSurvivesConfigEdit() async throws {
        StubProtocol.register(host) { [topic, t0] _, attempt in
            // attempt 0 stays open (no .end) so nothing reconnects before the edit
            attempt == 0 ? [.status(200), .line(openLine(time: t0, topic: topic)),
                            .line(ntfyLine(id: "qa-a", time: t0 + 1, topic: topic))]
                         : [.status(200), .line(openLine(time: t0 + 30, topic: topic))]
        }
        let (e, _) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId)
        let fault = HistoryFault(e.store)
        fault.failInserts(id: "qa-a")
        e.start()
        defer { e.stop() }
        let first = await eventually { StubProtocol.requests(self.host).count >= 1 }
        XCTAssertTrue(first, "HARNESS: no first connection")
        try await Task.sleep(for: .milliseconds(300))  // let qa-a arrive and fail
        XCTAssertNil(e.history.message(topicId: topicId, id: "qa-a"), "HARNESS: qa-a was stored, trigger did not bite")
        try e.update { c in c.topics.append(TopicConfig(serverId: c.servers[0].id, topic: "ntfybar-second-demo", label: "Second")) }
        let second = await eventually { StubProtocol.requests(self.host).count >= 2 }
        XCTAssertTrue(second, "HARNESS: no rebuilt stream")
        let req = StubProtocol.requests(host)[safe: 1]
        XCTAssertEqual(req?.url?.path.contains("ntfybar-second-demo"), true, "HARNESS: request 2 is the rebuild")
        XCTAssertLessThanOrEqual(req.flatMap(since) ?? .max, t0 + 1, "rebuilt stream must still ask since <= the failed time")
        fault.heal()
    }

    /// D-04: a message cleared from History must not come back on reconnect.
    func test_D04_clearedMessageDoesNotReturnOnReconnect() async throws {
        let released = Flag()
        StubProtocol.register(host) { [topic, t0] request, attempt in
            if attempt == 0 {
                return [.status(200), .line(openLine(time: t0, topic: topic)),
                        .line(ntfyLine(id: "qa-m", time: t0, topic: topic)), .until { released.value }, .end]
            }
            return [.status(200), .line(openLine(time: t0 + 20, topic: topic))]
                + replay(request, topic: topic, [("qa-m", t0)])
                + [.line(ntfyLine(id: "qa-z", time: t0 + 20, topic: topic))]
        }
        let (e, log) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId)
        e.start()
        defer { e.stop() }
        let notified = await eventually { log.notified.contains("qa-m") }
        XCTAssertTrue(notified, "HARNESS: qa-m never notified")
        e.clearHistory(topicId: nil)
        XCTAssertEqual(e.history.count(), 0, "HARNESS: history not empty after clear")
        released.set()
        let zStored = await eventually { e.history.message(topicId: self.topicId, id: "qa-z") != nil }
        XCTAssertTrue(zStored, "HARNESS: qa-z not stored")
        try await Task.sleep(for: .seconds(0.6))  // catch-up flush is 0.2 s
        let mBack = e.history.message(topicId: topicId, id: "qa-m") != nil
        let summaries = log.summaries
        XCTAssertEqual(log.notified.filter { $0 == "qa-m" }.count, 1, "replayed qa-m must never run live again")
        knownBug("D-04", "forensics: dedupe lives only in history") {
            XCTAssertFalse(mBack, "cleared qa-m came back into History")
            XCTAssertTrue(summaries.isEmpty, "false 'while away' summary: \(summaries)")
        }
    }
}

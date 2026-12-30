import Foundation
import XCTest
@testable import NtfyBarCore

@MainActor
final class OwnEchoQATests: QACase {
    /// Sends one text whose answer is lost (502): the entry stays without an id.
    private func sendAndLoseTheAnswer(_ e: Engine, _ topic: UUID, title: String) async {
        do {
            try await e.send([.text("lunch?")], topicId: topic, title: title, tags: [], priority: 3)
            XCTFail("HARNESS: the send did not fail")
        } catch {}
        XCTAssertEqual(e.ownEchoCount, 1, "HARNESS: nothing remembered")
    }

    func test_OW01_anotherDevicesUntaggedMessageIsAnnounced() async throws {
        let rig = OwnRig(dir: sandbox)
        let phone = rig.line("phone", "lunch?", tags: [], after: 3)
        let release = Flag()
        rig.serve([.until { release.value }, .line(phone)]) { _ in [.status(502), .end] }
        let (e, log) = try rig.launch()
        e.start()
        defer { e.stop() }
        await sendAndLoseTheAnswer(e, rig.topics[0].id, title: "Demo Mac")
        release.set()
        let stored = await eventually { e.history.count() == 1 }
        XCTAssert(stored, "HARNESS: not stored")
        evidence("when-stream.txt", phone)
        evidence("then-effects.txt", "notified \(log.notified), sent \(rig.sent(e)), unread \(e.history.unreadCount())")
        XCTAssertEqual(log.notified, ["phone"])
        XCTAssertEqual(e.history.unreadCount(), 1)
        XCTAssertEqual(rig.sent(e), [])
    }

    func test_OW02_anOlderMessageDoesNotUseUpTheSentOne() async throws {
        let rig = OwnRig(dir: sandbox)
        let old = rig.line("old", "lunch?", after: -3600), echo = rig.line("echo", "lunch?")
        let release = Flag()
        rig.serve([.until { release.value }, .line(old), .line(echo)]) { _ in [.delay(30), .status(200), .end] }
        let (e, log) = try rig.launch { $0.topics[0].processMissed = true }
        e.start()
        defer { e.stop() }
        let topic = rig.topics[0].id
        let sending = Task { try await e.send([.text("lunch?")], topicId: topic, title: "Demo Mac", tags: [], priority: 3) }
        defer { sending.cancel() }
        let posted = await eventually { StubProtocol.requests(rig.host).contains { $0.httpMethod == "POST" } }
        XCTAssert(posted, "HARNESS: no publish request")
        release.set()
        let stored = await eventually { e.history.count() == 2 }
        XCTAssert(stored, "HARNESS: \(e.history.count()) stored")
        evidence("when-stream.txt", old + "\n" + echo)
        evidence("then-effects.txt", "notified \(log.notified), sent \(rig.sent(e))")
        XCTAssertEqual(log.notified, ["old"])
        XCTAssertEqual(rig.sent(e), ["echo"])
    }

    /// Assumption: the server trims the title as it trims the message.
    func test_OW03_aTitleWithASpaceAtItsEndIsKnownAgain() async throws {
        let rig = OwnRig(dir: sandbox)
        rig.serve { _ in [.status(502), .end] }
        let (first, _) = try rig.launch()
        await sendAndLoseTheAnswer(first, rig.topics[0].id, title: "Demo ")
        first.stop()

        let echo = rig.line("echo", "lunch?", title: "Demo")
        rig.serve([.line(echo)]) { _ in [.status(502), .end] }
        let (e, log) = try rig.launch()
        e.start()
        defer { e.stop() }
        let stored = await eventually { e.history.count() == 1 }
        XCTAssert(stored, "HARNESS: not stored")
        evidence("when-stream.txt", "sent with title 'Demo ', delivered:\n" + echo)
        evidence("then-effects.txt", "notified \(log.notified), sent \(rig.sent(e))")
        XCTAssertEqual(rig.sent(e), ["echo"])
        XCTAssertEqual(log.notified, [])
    }

    func test_OW04_aMessageSentByCommandIsNotAnnouncedHere() async throws {
        let rig = OwnRig(dir: sandbox)
        let echo = rig.line("own1", "build-done"), other = rig.line("other", "build-done", tags: ["other-mac"], after: 2)
        let release = Flag()
        rig.serve([.until { release.value }, .line(echo), .line(other)]) { _ in [.status(200), .line(#"{"id":"own1"}"#), .end] }
        let (e, log) = try rig.launch {
            $0.publish.title = "Demo Mac"
            $0.topics[0].commandsSendFor = $0.commandIdentity(for: $0.topics[0])
        }
        e.start()
        defer { e.stop() }
        guard case let .command(command) = CLI.parse(["send", "--topic", rig.topics[0].id.uuidString, "--text", "-"]) else { return XCTFail("HARNESS: parse") }
        let context = CLIContext(now: rig.clock.now, timeZone: .current, newID: { UUID() }, randomTopicName: { "qa" }, folderExists: { _ in false })
        let outcome = try e.commandChange { config, rules, _ in
            CLI.run(command, input: "build-done", state: CLIState(config: config, rules: rules, live: .init(), version: "1.0"), context: context)
        }
        guard case let .work(.send(batch)) = outcome else { return XCTFail("HARNESS: the command was refused: \(outcome)") }
        guard case .send(1, false, nil) = await e.sendCommand(batch) else { return XCTFail("HARNESS: not sent") }
        release.set()
        let stored = await eventually { e.history.count() == 2 }
        XCTAssert(stored, "HARNESS: \(e.history.count()) stored")
        evidence("when-stream.txt", echo + "\n" + other)
        evidence("then-effects.txt", "notified \(log.notified), sent \(rig.sent(e))")
        XCTAssertEqual(rig.sent(e), ["own1"])
        XCTAssertEqual(log.notified, ["other"])  // PD-7 A: today
    }

    /// Sends, lets the echo and `newer` arrive, runs `drop`, reconnects (the server replays everything) and waits
    /// for one message that only comes after the replay.
    private func replayAfter(dir: URL, keep: Int?, newer: [String], drop: (Engine) -> Void) async throws -> (notified: [String], commands: [String], stored: [String]) {
        let rig = OwnRig(dir: dir)
        let lines = [rig.line("own1", "mine")] + newer.enumerated().map { rig.line($1, $1, tags: ["other-mac"], after: Int64(10 + $0)) }
        let release = Flag(), again = Flag()
        rig.serve([.until { release.value }] + lines.map { .line($0) }
                  + [.until { again.value }, .line(rig.line("last", "last", tags: ["other-mac"], after: 60))]) { _ in [.status(200), .line(#"{"id":"own1"}"#), .end] }
        let (e, log) = try rig.launch {
            $0.topics[0].command = CommandSettings(command: "true")
            if let keep { $0.topics[0].retention.count = keep }
        }
        e.start()
        defer { e.stop() }
        try await e.send([.text("mine")], topicId: rig.topics[0].id, title: "Demo Mac", tags: [], priority: 3)
        release.set()
        let arrived = await eventually { e.ownEchoCount == 0 && log.notified == newer }
        XCTAssert(arrived, "HARNESS: echo \(e.ownEchoCount), notified \(log.notified)")
        drop(e)
        XCTAssertNil(e.history.message(topicId: rig.topics[0].id, id: "own1"), "HARNESS: the sent message is still there")
        e.reconnectAll()
        let reconnected = await eventually { StubProtocol.requests(rig.host).filter { $0.httpMethod == "GET" }.count >= 2 }
        XCTAssert(reconnected, "HARNESS: no reconnect")
        again.set()
        let last = await eventually { e.history.message(topicId: rig.topics[0].id, id: "last") != nil }
        XCTAssert(last, "HARNESS: the replay did not finish")
        let commands = log.all.compactMap { effect -> String? in if case let .runCommand(_, m, _, _) = effect { m.ntfy.id } else { nil } }
        return (log.notified, commands, e.history.recent(limit: 20).map(\.ntfy.id).sorted())
    }

    func test_OW06_aClearedOrPurgedSentMessageStaysSilentOnReplay() async throws {
        let cleared = try await replayAfter(dir: sandbox.appendingPathComponent("clear"), keep: nil, newer: []) { $0.clearHistory(topicId: nil) }
        evidence("then-cleared.txt", "\(cleared)")
        XCTAssertEqual(cleared.notified, ["last"])
        XCTAssertEqual(cleared.commands, ["last"])
        XCTAssertEqual(cleared.stored, ["last"])

        let purged = try await replayAfter(dir: sandbox.appendingPathComponent("purge"), keep: 1, newer: ["n1", "n2"]) { _ in }
        evidence("then-purged.txt", "\(purged)")
        XCTAssertEqual(purged.notified, ["n1", "n2", "last"])
        XCTAssertEqual(purged.commands, ["n1", "n2", "last"])
        XCTAssertEqual(purged.stored, ["last"])
    }

    func test_OW07_aDamagedOwnSendEntryCostsOnlyItself() throws {
        let store = ConfigStore(directory: sandbox)
        try store.ensureDirectory()
        var state = StreamState()
        state.lastEventTime = ["server": 123]
        state.ownMessages = [.init(at: Date(timeIntervalSince1970: 1_800_000_000), id: "topic/kept")]
        try store.saveState(state)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.stateURL)) as? [String: Any])
        let list = try XCTUnwrap(json["ownMessages"] as? [Any])
        json["ownMessages"] = [["at": "not a date", "id": "topic/broken"]] + list
        func write() throws { try JSONSerialization.data(withJSONObject: json).write(to: store.stateURL) }
        try write()
        evidence("given-state.json", try String(contentsOf: store.stateURL, encoding: .utf8))
        let damaged = store.loadState()
        XCTAssertEqual(damaged.lastEventTime, ["server": 123])
        XCTAssertEqual(damaged.ownMessages.map(\.id), ["topic/kept"])

        json["ownMessages"] = nil  // an older version's file
        try write()
        let older = store.loadState()
        XCTAssertEqual(older.lastEventTime, ["server": 123])
        XCTAssertEqual(older.ownMessages, [])
        evidence("then-loaded.txt", "damaged: \(damaged.lastEventTime) \(damaged.ownMessages.map { $0.id ?? "-" })\nolder: \(older.lastEventTime) \(older.ownMessages.count) entries")
    }

    /// Sends `text` with `tags` and loses the answer; then the server gives it back as `echo` after a restart.
    private func sentBack(_ text: String, title: String = "Demo", tags: [String], echo: (OwnRig) -> String) async throws -> (sent: [String], notified: [String]) {
        let rig = OwnRig(dir: sandbox.appendingPathComponent(UUID().uuidString))
        rig.serve { _ in [.status(502), .end] }
        let (first, _) = try rig.launch()
        _ = try? await first.publish(PublishRequest(topicId: rig.topics[0].id, title: title, message: text, tags: tags), rateKey: nil)
        XCTAssertEqual(first.ownEchoCount, 1, "HARNESS: nothing remembered")
        first.stop()
        rig.serve([.line(echo(rig))]) { _ in [.status(502), .end] }
        let (e, log) = try rig.launch()
        e.start()
        defer { e.stop() }
        let stored = await eventually { e.history.count() == 1 }
        XCTAssert(stored, "HARNESS: not stored")
        evidence("then-effects.txt", "tags \(tags): notified \(log.notified), sent \(rig.sent(e))")
        return (rig.sent(e), log.notified)
    }

    func test_OW08_emptyTagsAndTagsWithACommaAreKnownAgain() async throws {
        let empty = try await sentBack("lunch?", tags: ["", " "]) { $0.line("echo", "lunch?", title: "Demo", tags: []) }
        XCTAssertEqual(empty.sent, ["echo"])
        XCTAssertEqual(empty.notified, [])
        let comma = try await sentBack("lunch?", tags: ["a, b"]) { $0.line("echo", "lunch?", title: "Demo", tags: ["a", "b"]) }
        XCTAssertEqual(comma.sent, ["echo"])
        XCTAssertEqual(comma.notified, [])
    }

    func test_OW09_aTextWithBackslashNIsKnownAgain() async throws {
        let got = try await sentBack("one\\ntwo", tags: ["ntfybar-mac"]) { $0.line("echo", "one\ntwo", title: "Demo", tags: ["ntfybar-mac"]) }
        XCTAssertEqual(got.sent, ["echo"])
        XCTAssertEqual(got.notified, [])
    }

    func test_OW10_aServerClockHalfAnHourOffDoesNotHideTheEcho() async throws {
        let got = try await sentBack("lunch?", tags: ["ntfybar-mac"]) { $0.line("echo", "lunch?", title: "Demo", tags: ["ntfybar-mac"], after: 1800) }
        XCTAssertEqual(got.sent, ["echo"])
        XCTAssertEqual(got.notified, [])
    }
}

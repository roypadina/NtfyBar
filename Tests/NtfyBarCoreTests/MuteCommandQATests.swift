import Foundation
import XCTest
@testable import NtfyBarCore

/// One command through the engine's own transaction, as the app runs it, at a made-up time.
@MainActor
private func qaCommand(_ engine: Engine, _ args: [String], now: Date) throws -> CLIAnswer {
    guard case let .command(command) = CLI.parse(args) else { throw CLIProblem("failed", "HARNESS: \(args) did not parse") }
    let context = CLIContext(now: now, timeZone: TimeZone(identifier: "UTC")!, newID: { UUID() },
                             randomTopicName: { "qa-random" }, folderExists: { _ in false })
    let outcome = try engine.commandChange { config, rules, _ in
        CLI.run(command, input: nil, state: CLIState(config: config, rules: rules, live: .init(), version: "1.0"), context: context)
    }
    switch outcome {
    case let .answer(answer), let .saveConfig(_, answer): return answer
    default: throw CLIProblem("failed", "HARNESS: unexpected outcome")
    }
}

final class MuteCommandQATests: QACase {
    @MainActor
    func test_MP01_timedPauseEndsByItselfAlsoAfterARestart() async throws {
        let host = uniqueHost(), topicId = UUID()
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970).rounded())  // the config file stores whole seconds
        let t0 = Int64(start.timeIntervalSince1970) - 1000
        let clock = QAClock(start)
        let send = (Flag(), Flag(), Flag())
        let line: @Sendable (String, Int64) -> String = { ntfyLine(id: $0, time: $1, topic: "qa-pause") }
        StubProtocol.register(host) { _, attempt in
            let head: [StubProtocol.Step] = [.status(200), .line(openLine(time: t0, topic: "qa-pause"))]
            return attempt == 0
                ? head + [.until { send.0.value }, .line(line("m1", t0 + 1))]
                : head + [.until { send.1.value }, .line(line("m2", t0 + 2)), .until { send.2.value }, .line(line("m3", t0 + 3))]
        }
        let store = ConfigStore(directory: sandbox)
        var config = Config()
        config.servers = [ServerConfig(url: "https://\(host)")]
        config.topics = [TopicConfig(id: topicId, serverId: config.servers[0].id, topic: "qa-pause", label: "Demo")]
        try store.saveConfig(config)
        func open() throws -> (Engine, EffectLog) {
            // A huge keepalive timeout: the clock jumps by hours and must not look like a silent connection.
            let engine = try Engine(store: ConfigStore(directory: sandbox), session: StubProtocol.session(),
                                    timing: .init(keepaliveTimeout: 1e9, watchdogInterval: 0.05, backoff: Backoff(base: 0.05, cap: 0.2)),
                                    catchUpDebounce: 0.2, now: { clock.now })
            let log = EffectLog()
            engine.onEffects = { log.all += $0 }
            engine.start()
            return (engine, log)
        }
        func stored(_ engine: Engine, _ id: String) async -> Bool {
            await eventually { engine.history.message(topicId: topicId, id: id) != nil }
        }

        let (first, firstLog) = try open()
        let paused = try qaCommand(first, ["pause", "--for", "2h"], now: clock.now)
        XCTAssertEqual(paused.exit, 0, "HARNESS: \(paused.err)")
        send.0.set()
        let got1 = await stored(first, "m1")
        XCTAssertTrue(got1, "HARNESS: m1 not stored")
        XCTAssertEqual(firstLog.notified, [])
        first.stop()

        let (second, log) = try open()
        defer { second.stop() }
        clock.advance(by: 3600)
        send.1.set()
        let got2 = await stored(second, "m2")
        XCTAssertTrue(got2, "HARNESS: m2 not stored")
        XCTAssertEqual(log.notified, [], "still paused one hour in, after a restart")
        clock.advance(by: 3601)
        send.2.set()
        let got3 = await stored(second, "m3")
        XCTAssertTrue(got3, "HARNESS: m3 not stored")
        let announced = await eventually { !log.notified.isEmpty }
        XCTAssertTrue(announced)
        XCTAssertEqual(log.notified, ["m3"])
        let status = try qaCommand(second, ["status", "--json"], now: clock.now)
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(status.out.utf8))
        XCTAssertEqual(json["paused"], .bool(false))
        evidence("when-pause.txt", paused.out)
        evidence("then-status.txt", "announced: \(log.notified)\n\(status.out)")
    }

    func test_MP02_untilAClockTimeThatIsSkippedFiresTheSameNight() throws {
        let zone = TimeZone(identifier: "Asia/Jerusalem")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 3, day: 26)))
        let skipped = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 3, day: 26, hour: 2, minute: 30)))
        XCTAssertNotEqual(calendar.component(.hour, from: skipped), 2, "HARNESS: 02:30 exists that night")
        guard case let .command(command) = CLI.parse(["pause", "--until", "02:30"]) else { return XCTFail("HARNESS: parse") }
        let context = CLIContext(now: now, timeZone: zone, newID: { UUID() }, randomTopicName: { "qa" }, folderExists: { _ in false })
        let deadline = try CLI.deadline(command, context: context)
        evidence("then-deadline.txt", "now \(now)\nuntil 02:30 -> \(deadline) (\(deadline.timeIntervalSince(now) / 3600) h later)")
        XCTAssertGreaterThan(deadline, now)
        XCTAssertLessThanOrEqual(deadline.timeIntervalSince(now), 3 * 3600)
    }

    @MainActor
    func test_MP03_anUnrelatedSettingDoesNotRepeatTheSignInNotice() throws {
        let store = ConfigStore(directory: sandbox)
        var config = Config()
        config.servers = [ServerConfig(url: "https://\(uniqueHost())", auth: .token("tk_qa_fake"))]
        config.topics = [TopicConfig(serverId: config.servers[0].id, topic: "qa-notice", label: "Demo")]
        try store.saveConfig(config)
        let engine = try Engine(store: store, session: StubProtocol.session())
        defer { engine.stop() }
        var notices: [NotificationText] = []
        engine.onServerRefusal = { notices.append($0) }
        engine.streamChanged(.authFailed(status: 401), serverId: config.servers[0].id)
        XCTAssertEqual(notices.count, 1, "HARNESS: no first notice")
        let answer = try qaCommand(engine, ["settings", "set", "bellOpens", "menu"], now: Date())
        XCTAssertEqual(answer.exit, 0, "HARNESS: \(answer.err)")
        XCTAssertEqual(engine.config.bellOpens, .menu, "HARNESS: the setting was not saved")
        engine.streamChanged(.authFailed(status: 401), serverId: config.servers[0].id)
        evidence("then-notices.txt", answer.out + notices.map { "\($0.title) | \($0.body)" }.joined(separator: "\n"))
        XCTAssertEqual(notices.count, 1)
    }
}

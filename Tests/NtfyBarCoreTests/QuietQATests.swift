import XCTest
@testable import NtfyBarCore

/// Q — a muted topic on a stubbed server: stored, copied and handed to the command, and quiet.
@MainActor
final class QuietQATests: QACase {
    let host = uniqueHost()
    let topic = "ntfybar-\(UUID().uuidString.prefix(10).lowercased())"
    let topicId = UUID()

    /// Q-02: the plan's and the rules' alerts, sound and URL, and the flood notice, are all dropped.
    func test_Q02_mutedTopicIsQuietForPlanAndRules() async throws {
        let t = Int64(Date().timeIntervalSince1970) - 100, unmuted = Flag()
        StubProtocol.register(host) { [topic] _, attempt in
            func line(_ id: String, _ time: Int64) -> StubProtocol.Step { .line(ntfyLine(id: id, time: time, topic: topic, title: "Title", extra: ["click": "https://qa.invalid/x"])) }
            guard attempt == 0 else { return [.status(200), .line(openLine(time: t, topic: topic))] }
            return [.status(200), .line(openLine(time: t, topic: topic))] + (1...8).map { line("qa-\($0)", t + 1) }
                + [.until { unmuted.value }, line("qa-after", t + 2)]
        }
        let clock = QAClock()
        let (e, log) = try makeQAEngine(dir: sandbox, host: host, topic: topic, topicId: topicId, now: { clock.now }) { c in
            c.topics[0].mutedUntil = .distantFuture
            c.topics[0].copyToClipboard = true
            c.topics[0].command = CommandSettings(command: "true")  // an effect only: the core never runs it
        }
        try e.updateRules {
            $0 = [Rule(name: "loud", conditions: [RuleStep("builtin.titleContains", ["needle": .string("Title")])], actions: [RuleStep("builtin.popup"), RuleStep("builtin.playSound", ["name": .string("Glass")]),
                                               RuleStep("builtin.openClick")])]
        }
        e.start()
        defer { e.stop() }
        func kinds(_ effects: [Effect]) -> [String: Int] {
            effects.reduce(into: [:]) { out, effect in
                let kind = switch effect {
                case .notify: "notify"
                case .popup, .pluginPopup: "popup"
                case .summaryPopup: "summaryPopup"
                case .summaryNotification: "summaryNotification"
                case .floodNotification: "floodNotification"
                case .playSound: "sound"
                case .openURL: "openURL"
                case .copy: "copy"
                case .runCommand: "command"
                default: "other"
                }
                out[kind, default: 0] += 1
            }
        }
        let arrived = await eventually { e.history.recent(limit: 20).count == 8 && log.copies.count == 8 }
        XCTAssertTrue(arrived, "HARNESS: 8 messages did not arrive")
        try await Task.sleep(for: .milliseconds(500))
        let muted = kinds(log.all)
        XCTAssertEqual(e.history.recent(limit: 20).filter { !$0.read }.count, 8, "all stored, unread")
        XCTAssertEqual(muted, ["copy": 8, "command": 8], "a muted topic only copies and runs its command")

        // Past the flood guard's 10 s window: the muted burst above also counted there, and this scenario is about the mute.
        clock.advance(by: 11)
        e.mute(topicId, until: nil)
        log.all = []
        unmuted.set()
        let alerted = await eventually { log.notified.contains("qa-after") }
        evidence("then-effects.txt", "muted burst of 8: \(muted)\nafter unmute, 11 s later: \(kinds(log.all))")
        XCTAssertTrue(alerted, "once unmuted the next message notifies, got \(kinds(log.all))")
        let loud = kinds(log.all)
        XCTAssertEqual([loud["popup"], loud["sound"], loud["openURL"]].compactMap { $0 }.count, 3, "HARNESS: the rule adds no popup, sound and URL, got \(loud)")
    }
}

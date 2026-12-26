import AppKit
import NtfyBarCore
import XCTest
@testable import NtfyBarApp

/// Q — muted topics.
@MainActor
final class MuteQATests: QACase {
    /// Q-01: the output notification of a muted topic's command is not posted; the output is still copied.
    func test_Q01_mutedTopicCommandOutputPostsNoNotification() async throws {
        // H11: the command's zsh reads no user .zshenv.
        let zdot = ProcessInfo.processInfo.environment["ZDOTDIR"]
        setenv("ZDOTDIR", sandbox.path, 1)
        defer { if let zdot { setenv("ZDOTDIR", zdot, 1) } else { unsetenv("ZDOTDIR") } }
        let app = try QAApp(sandbox: sandbox) { c in
            c.topics[0].alerts = Dictionary(uniqueKeysWithValues: (1...5).map { (String($0), AlertBand(show: .nothing)) })
        }
        defer { app.close() }
        try app.engine.updateRules {
            $0 = [Rule(name: "out", conditions: [RuleStep("builtin.titleContains", ["needle": .string("Title")])], actions: [RuleStep("builtin.runCommand", ["command": .string("printf qa-output"), "copyOutput": .bool(true),
                                                                             "outputTitle": .string("qa {output}")])])]
        }
        func run(_ id: String) async -> (copied: Bool, titles: [String]) {
            app.clearPosted()
            app.pasteboard.clearContents()
            let m = app.add(id)
            app.model.performer.perform(app.engine.dispatcher.handle(m, config: app.engine.config, now: Date()))
            let copied = await qaEventually { app.pasteboard.string(forType: .string) == "qa-output" }
            return (copied, app.posted.map(\.title))
        }
        evidence("given-rule.txt", "Run command `printf qa-output`, copy what it prints, notification title `qa {output}`; alerts: nothing")

        let loud = await run("loud")
        XCTAssertTrue(loud.copied, "HARNESS: the command did not run on the unmuted topic")
        XCTAssertEqual(loud.titles, ["qa qa-output"], "HARNESS: the unmuted topic posts its output notification")

        app.engine.mute(app.topics[0].id, until: .distantFuture)
        XCTAssertTrue(app.engine.config.topics[0].isMuted(at: Date()), "HARNESS: not muted")
        let quiet = await run("quiet")
        evidence("then-posted.txt", "unmuted: \(loud.titles) copied \(loud.copied)\nmuted: \(quiet.titles) copied \(quiet.copied)")
        XCTAssertTrue(quiet.copied, "the muted topic's command still runs and its output is copied")
        knownBug("Q-01", "EffectPerformer.swift runCommand onResult posts with no mute check") {
            XCTAssertEqual(quiet.titles, [], "a muted topic posts no notification")
        }
    }

    /// Q-03: Until Tomorrow is 8:00 local of the next calendar day, the words name the day, a mute survives a relaunch.
    func test_Q03_untilTomorrowWordsAndRelaunch() throws {
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        func at(_ calendar: Calendar, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)))
        }
        let iso = ISO8601DateFormatter()
        var lines: [String] = []
        for (from, expected) in [((3, 28, 23, 59), "2026-03-29T06:00:00Z"), ((3, 29, 0, 1), "2026-03-30T06:00:00Z"), ((10, 24, 23, 59), "2026-10-25T07:00:00Z")] {
            let now = try at(berlin, from.0, from.1, from.2, from.3)
            let until = iso.string(from: MuteTime.tomorrow.until(now, calendar: berlin))
            lines.append("Berlin \(from) -> \(until)")
            XCTAssertEqual(until, expected, "from \(from)")
        }

        let late = try at(.current, 5, 10, 23, 30), tomorrowsWeekday = late.addingTimeInterval(3600).formatted(.dateTime.weekday(.wide))
        let soon = MuteTime.words(late.addingTimeInterval(20 * 60), now: late), past = MuteTime.words(late.addingTimeInterval(3600), now: late)
        lines.append("23:30 +20m: \(soon)\n23:30 +1h: \(past)")
        XCTAssertFalse(soon.contains(late.formatted(.dateTime.weekday(.wide))) || soon.contains(tomorrowsWeekday), "same day: no weekday, got \(soon)")
        XCTAssertTrue(past.contains(tomorrowsWeekday), "after midnight: names \(tomorrowsWeekday), got \(past)")

        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        let tomorrow = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 86_400).rounded(.down))
        app.engine.mute(app.topics[0].id, until: .distantFuture)
        app.engine.mute(app.topics[1].id, until: tomorrow)
        let again = try Engine(store: app.store)
        defer { again.stop() }
        let muted = again.config.topics.map(\.mutedUntil)
        lines.append("after relaunch: \(muted)")
        evidence("then-mute.txt", lines.joined(separator: "\n"))
        XCTAssertEqual(muted, [.distantFuture, tomorrow])
        XCTAssertTrue(again.config.topics.allSatisfy { $0.isMuted(at: Date()) })
        XCTAssertEqual(MuteTime.words(try XCTUnwrap(muted[0]), now: Date()), "until you turn it back on")
    }
}

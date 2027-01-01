import Foundation
import Testing
@testable import NtfyBarCore

@Suite("Dispatcher history decisions")
@MainActor
struct NoticeDecisionTests {
    let fixture = DispatcherTests()
    let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func reasonAndEffectsMatchForEachDispatchPath() {
        let id = fixture.topicId
        let config = fixture.config
        let message = makeMessage(topicId: id, title: "x")
        let catchUp = makeMessage(topicId: id, title: "x", isCatchUp: true)
        var missed = config
        missed.topics[0].processMissed = true
        var muted = config
        muted.topics[0].mutedUntil = now.addingTimeInterval(60)
        muted.topics[0].copyToClipboard = true
        muted.topics[0].command = CommandSettings(command: "true")
        var paused = muted
        paused.topics[0].mutedUntil = nil
        paused.pausedUntil = now.addingTimeInterval(60)
        var both = paused
        both.topics[0].mutedUntil = muted.topics[0].mutedUntil
        var quiet = both
        quiet.topics[0].alerts["3"] = AlertBand(show: .nothing, sound: "Basso")
        var expired = paused
        expired.pausedUntil = now.addingTimeInterval(-1)
        var popup = config
        popup.topics[0].alerts["3"] = AlertBand(show: .popup, timeoutSec: 10)
        var banner = config
        banner.topics[0].alerts["3"] = AlertBand(show: .notification)
        var card = config
        card.topics[0].popup.card = PluginCard(providerId: "com.example.card.show")
        let copy = RuleStep("builtin.copy", ["what": .string("title")])
        let missing = RuleStep("example.missing")

        func compare(_ m: Message, _ c: Config, _ reason: String?, _ kinds: [String], rule: Rule? = nil, badCard: Bool = false) {
            let dispatch = Dispatcher(rules: RuleEngine(rules: rule.map { [$0] } ?? [], registry: cardRegistry(throwing: badCard)))
            let compat = Dispatcher(rules: RuleEngine(rules: rule.map { [$0] } ?? [], registry: cardRegistry(throwing: badCard)))
            let decision = dispatch.decide(m, config: c, now: now)
            #expect(decision.notShown == reason)
            #expect(fixture.kinds(decision.effects) == kinds)
            #expect(decision.effects == compat.handle(m, config: c, now: now))
            #expect(dispatch.flushCatchUp(config: c, now: now) == compat.flushCatchUp(config: c, now: now))
        }

        compare(message, config, nil, ["notify", "popup"])
        compare(makeMessage(topicId: UUID()), config, nil, [])
        compare(catchUp, config, "away", [])
        compare(catchUp, paused, "away", [])
        compare(catchUp, missed, nil, ["notify", "popup"])
        compare(message, muted, "muted", ["copy", "command"])
        compare(message, paused, "paused", ["copy"])
        compare(message, both, "muted", ["copy"])
        compare(message, quiet, "off", ["copy"])
        compare(message, expired, nil, ["notify", "popup", "copy", "command"])
        compare(message, popup, nil, ["popup"])
        compare(message, banner, nil, ["notify"])
        compare(message, card, nil, ["notify", "pluginPopup"])
        compare(message, card, nil, ["notify", "popup"], badCard: true)

        let hit = [RuleStep("builtin.titleContains", ["needle": .string("x")])]
        func rule(_ actions: [RuleStep], instead: Bool = true) -> Rule {
            Rule(name: "Example", conditions: hit, actions: actions, skipTopicDefaults: instead)
        }
        compare(message, config, "off", [], rule: rule([]))
        compare(message, config, "off", ["copy"], rule: rule([missing, copy]))
        compare(message, config, nil, ["notify", "popup"], rule: rule([missing]))
        compare(message, config, nil, ["notify", "popup", "copy"], rule: rule([copy], instead: false))
    }

    @Test func floodIsCountedTheSameThroughMuteAndPauseAndEndsAfterSilence() {
        var config = fixture.config
        let id = fixture.topicId
        let dispatch = Dispatcher(flood: FloodGuard(threshold: 1))
        let compat = Dispatcher(flood: FloodGuard(threshold: 1))
        let cases: [(offset: Double, muted: Bool, paused: Bool, reason: String?, kinds: [String])] = [
            (0, false, false, nil, ["notify", "popup"]),
            (1, false, false, "flood", ["floodNotification", "summaryPopup"]),
            (2, false, false, "flood", ["summaryPopup"]),
            (3, true, false, "muted", []),
            (4, false, true, "paused", []),
            (5, true, true, "muted", []),
            (6, false, false, "flood", ["summaryPopup"]),
            (16, false, false, nil, ["notify", "popup"])
        ]
        for c in cases {
            let message = makeMessage(topicId: id)
            let at = now.addingTimeInterval(c.offset)
            config.topics[0].mutedUntil = c.muted ? at.addingTimeInterval(1) : nil
            config.pausedUntil = c.paused ? at.addingTimeInterval(1) : nil
            let result = dispatch.decide(message, config: config, now: at)
            #expect(result.notShown == c.reason)
            #expect(fixture.kinds(result.effects) == c.kinds)
            #expect(result.effects == compat.handle(message, config: config, now: at))
            if c.offset == 6 {
                #expect(result.effects == [.summaryPopup(topicId: id, label: "Builds", count: 6)])
            }
        }
    }
}

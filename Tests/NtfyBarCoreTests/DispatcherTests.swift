import Foundation
import Testing
@testable import NtfyBarCore

@Suite("Dispatcher")
@MainActor
struct DispatcherTests {
    var config = Config()
    let topicId = UUID()
    let now = Date(timeIntervalSince1970: 1_700_000_000)

    init() {
        var t = TopicConfig(id: topicId, serverId: config.servers[0].id, topic: "ntfybar-9f3a1c7b2e", label: "Builds")
        t.alerts = AlertBand.expand(notify: true, popup: { var p = PopupSettings(); p.enabled = true; return p }(), soundOverride: nil)
        config.topics = [t]
    }

    func kinds(_ effects: [Effect]) -> [String] {
        effects.map {
            switch $0 {
            case .notify: "notify"
            case .popup: "popup"
            case .pluginPopup: "pluginPopup"
            case .summaryPopup: "summaryPopup"
            case .summaryNotification: "summaryNotification"
            case .floodNotification: "floodNotification"
            case .copy: "copy"
            case .attachment: "attachment"
            case .playSound: "sound"
            case .runCommand: "command"
            case .runShortcut: "shortcut"
            case .openURL: "open"
            case .publish: "publish"
            }
        }
    }

    @Test func liveMessageRunsTopicDefaults() {
        var c = config
        c.topics[0].copyToClipboard = true
        c.topics[0].command = CommandSettings(command: "echo hi")
        let d = Dispatcher()
        let effects = d.handle(makeMessage(topicId: topicId, priority: 5), config: c, now: now)
        #expect(kinds(effects) == ["notify", "popup", "sound", "copy", "command"])
        #expect(effects.contains(.playSound("Basso")))
    }

    @Test func bandDecidesPopupTimeoutAndSound() {
        var c = config
        c.topics[0].alerts["5"] = AlertBand(show: .popup, timeoutSec: 0, sound: "Basso")
        c.topics[0].alerts["3"] = AlertBand(show: .popup, timeoutSec: 10)
        let urgent = Dispatcher().handle(makeMessage(topicId: topicId, priority: 5), config: c, now: now)
        #expect(kinds(urgent) == ["popup", "sound"])
        if case let .popup(req) = urgent[0] { #expect(req.settings.timeoutSec == 0) } else { Issue.record("no popup") }
        #expect(urgent.contains(.playSound("Basso")))
        let normal = Dispatcher().handle(makeMessage(topicId: topicId, priority: 3), config: c, now: now)
        #expect(kinds(normal) == ["popup"])
        if case let .popup(req) = normal[0] { #expect(req.settings.timeoutSec == 10) } else { Issue.record("no popup") }
    }

    @Test func bandNothingRunsNoAlertButStillCopies() {
        var c = config
        c.topics[0].alerts["2"] = AlertBand(show: .nothing)
        c.topics[0].copyToClipboard = true
        #expect(kinds(Dispatcher().handle(makeMessage(topicId: topicId, priority: 2), config: c, now: now)) == ["copy"])
    }

    @Test func cardRunsThePluginActionInsteadOfThePopup() {
        var c = config
        c.topics[0].popup.card = PluginCard(providerId: "com.example.card.show")
        c.topics[0].alerts["5"] = AlertBand(show: .both, timeoutSec: 0, sound: "Basso")
        let m = makeMessage(topicId: topicId, priority: 5)
        #expect(kinds(Dispatcher(rules: RuleEngine(registry: cardRegistry())).handle(m, config: c, now: now)) == ["notify", "pluginPopup", "sound"])
        #expect(kinds(Dispatcher(rules: RuleEngine(registry: cardRegistry(throwing: true))).handle(m, config: c, now: now)) == ["notify", "popup", "sound"])
    }

    @Test func cardsFallBackOnlyWhenTheProviderFails() {
        var c = config
        let id = "com.example.card.show"
        c.topics[0].popup.card = PluginCard(providerId: id)
        let message = makeMessage(topicId: topicId)
        #expect(kinds(Dispatcher().handle(message, config: c, now: now)) == ["notify", "popup"])
        let registry = ProviderRegistry()
        registry.register(ProviderDescriptor(id: id, kind: .action, name: "Card", description: "")) { _, _ -> ActionOutput in
            ActionOutput()
        }
        let dispatcher = Dispatcher(rules: RuleEngine(registry: registry))
        #expect(kinds(dispatcher.handle(message, config: c, now: now)) == ["notify"])
    }

    @Test func ruleInsteadSkipsThePlanAndAlsoAddsToIt() {
        let hit = [RuleStep("builtin.titleContains", ["needle": .string("x")])]
        let copy = [RuleStep("builtin.copy", ["what": .string("title")])]
        let m = makeMessage(topicId: topicId, title: "x")
        let instead = Dispatcher(rules: RuleEngine(rules: [Rule(name: "i", conditions: hit, actions: copy, skipTopicDefaults: true)]))
        #expect(kinds(instead.handle(m, config: config, now: now)) == ["copy"])
        let also = Dispatcher(rules: RuleEngine(rules: [Rule(name: "a", conditions: hit, actions: copy)]))
        #expect(kinds(also.handle(m, config: config, now: now)) == ["notify", "popup", "copy"])
    }

    @Test func insteadKeepsThePlanOnlyWhenAllActionsFail() {
        let hit = [RuleStep("builtin.titleContains", ["needle": .string("x")])]
        let failed = RuleStep("com.example.missing")
        let copy = RuleStep("builtin.copy", ["what": .string("title")])
        let m = makeMessage(topicId: topicId, title: "x")
        let cases: [([RuleStep], [String])] = [([failed], ["notify", "popup"]), ([], []), ([failed, copy], ["copy"])]
        for (actions, expected) in cases {
            let rule = Rule(name: "Instead", conditions: hit, actions: actions, skipTopicDefaults: true)
            #expect(kinds(Dispatcher(rules: RuleEngine(rules: [rule])).handle(m, config: config, now: now)) == expected)
        }
    }

    @Test func catchUpSummaryUnlessEveryBandShowsNothing() {
        var c = config
        for k in c.topics[0].alerts.keys { c.topics[0].alerts[k]?.show = .nothing }
        let d = Dispatcher()
        _ = d.handle(makeMessage(topicId: topicId, isCatchUp: true), config: c, now: now)
        #expect(d.flushCatchUp(config: c, now: now).isEmpty)
        c.topics[0].alerts["1"]?.show = .popup
        _ = d.handle(makeMessage(topicId: topicId, isCatchUp: true), config: c, now: now)
        #expect(d.flushCatchUp(config: c, now: now) == [.summaryNotification(topicId: topicId, label: "Builds", count: 1)])
        // a topic whose only effect is the clipboard, a download or a command is told about missed messages too (PD-1)
        c.topics[0].alerts["1"]?.show = .nothing
        let summary = [Effect.summaryNotification(topicId: topicId, label: "Builds", count: 1)]
        var effectful = [c.topics[0], c.topics[0], c.topics[0]]
        effectful[0].copyToClipboard = true
        effectful[1].downloadAttachments = true
        effectful[2].command = CommandSettings(command: "say hi")
        for topic in effectful {
            var cc = c
            cc.topics[0] = topic
            _ = d.handle(makeMessage(topicId: topicId, isCatchUp: true), config: cc, now: now)
            #expect(d.flushCatchUp(config: cc, now: now) == summary)
        }
        c.topics[0].command = CommandSettings(command: "  ")
        _ = d.handle(makeMessage(topicId: topicId, isCatchUp: true), config: c, now: now)
        #expect(d.flushCatchUp(config: c, now: now).isEmpty, "a whitespace command is no effect")
    }

    @Test func unknownTopicDoesNothing() {
        #expect(Dispatcher().handle(makeMessage(topicId: UUID()), config: config, now: now).isEmpty)
    }

    @Test func catchUpIsSummarisedOnce() {
        let d = Dispatcher()
        for i in 0..<4 {
            #expect(d.handle(makeMessage(topicId: topicId, id: "c\(i)", isCatchUp: true), config: config, now: now).isEmpty)
        }
        #expect(d.flushCatchUp(config: config, now: now) == [.summaryNotification(topicId: topicId, label: "Builds", count: 4)])
        #expect(d.flushCatchUp(config: config, now: now).isEmpty, "flushed once")
    }

    @Test func processMissedTreatsCatchUpAsLive() {
        var c = config
        c.topics[0].processMissed = true
        let d = Dispatcher()
        #expect(kinds(d.handle(makeMessage(topicId: topicId, isCatchUp: true), config: c, now: now)) == ["notify", "popup"])
        #expect(d.flushCatchUp(config: c, now: now).isEmpty)
    }

    @Test func pauseKeepsOnlyQuietEffects() {
        var c = config
        c.topics[0].copyToClipboard = true
        c.topics[0].command = CommandSettings(command: "echo hi")
        c.pausedUntil = now.addingTimeInterval(600)
        let d = Dispatcher()
        #expect(kinds(d.handle(makeMessage(topicId: topicId, priority: 5), config: c, now: now)) == ["copy"])
        _ = d.handle(makeMessage(topicId: topicId, isCatchUp: true), config: c, now: now)
        #expect(d.flushCatchUp(config: c, now: now).isEmpty, "no summary while paused")
    }

    @Test func floodCollapsesBannersAndPopupsUntilBurstEnds() {
        let d = Dispatcher()
        var log: [[String]] = []
        var summaries: [Int] = []
        for i in 0..<8 {
            let effects = d.handle(makeMessage(topicId: topicId, id: "f\(i)"), config: config, now: now.addingTimeInterval(Double(i)))
            log.append(kinds(effects))
            for e in effects { if case let .summaryPopup(_, _, n) = e { summaries.append(n) } }
        }
        #expect(log.prefix(5).allSatisfy { $0 == ["notify", "popup"] })
        #expect(log[5] == ["floodNotification", "summaryPopup"], "one notice when the burst starts")
        #expect(log[6] == ["summaryPopup"] && log[7] == ["summaryPopup"], "then silence, only the counter")
        #expect(summaries == [1, 2, 3])
        // 10 s of silence ends the burst.
        let after = d.handle(makeMessage(topicId: topicId, id: "late"), config: config, now: now.addingTimeInterval(7 + 10))
        #expect(kinds(after) == ["notify", "popup"])
    }

    @Test func catchUpReplayDoesNotTripTheFloodGuard() {
        let d = Dispatcher()
        for i in 0..<20 { _ = d.handle(makeMessage(topicId: topicId, id: "c\(i)", isCatchUp: true), config: config, now: now) }
        #expect(kinds(d.handle(makeMessage(topicId: topicId, id: "live"), config: config, now: now)) == ["notify", "popup"])
    }

    @Test func processMissedReplayIsFloodGuarded() {
        var c = config
        c.topics[0].processMissed = true
        let d = Dispatcher()
        var all: [String] = []
        for i in 0..<20 { all += kinds(d.handle(makeMessage(topicId: topicId, id: "c\(i)", isCatchUp: true), config: c, now: now)) }
        #expect(all.filter { $0 == "popup" }.count == 5)
        #expect(all.filter { $0 == "floodNotification" }.count == 1)
    }

    @Test func expiredPauseRunsEverything() {
        var c = config
        c.pausedUntil = now.addingTimeInterval(-1)
        #expect(kinds(Dispatcher().handle(makeMessage(topicId: topicId), config: c, now: now)) == ["notify", "popup"])
    }

    @Test func floodGuardWindowIsSliding() {
        var g = FloodGuard()
        for i in 0..<5 { #expect(g.record(topicId, at: now.addingTimeInterval(Double(i) * 3)) == nil) }
        #expect(g.record(topicId, at: now.addingTimeInterval(15)) == nil, "only 4 in the last 10 s")
    }

    /// A muted topic is quiet, and still copies and runs its command; the other topics go on as before.
    @Test func mutedTopic() {
        var c = config
        c.topics[0].copyToClipboard = true
        c.topics[0].command = CommandSettings(command: "true")
        c.topics[0].mutedUntil = now.addingTimeInterval(60)
        let d = Dispatcher()
        #expect(kinds(d.handle(makeMessage(topicId: topicId), config: c, now: now)) == ["copy", "command"])
        #expect(kinds(d.handle(makeMessage(topicId: topicId), config: c, now: now.addingTimeInterval(61))).contains("notify"))
        _ = d.handle(makeMessage(topicId: topicId, isCatchUp: true), config: c, now: now)
        #expect(d.flushCatchUp(config: c, now: now).isEmpty, "no while-away notice either")
    }
}

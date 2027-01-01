import Foundation
import SQLite3
import Testing
@testable import NtfyBarCore

@Suite("Engine notification history")
@MainActor
struct EngineNoticeHistoryTests {
    let topicId = UUID()
    let other = UUID()
    let host = uniqueHost()
    let topic = "notice-history"
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let marker = "SyntheticPrivateFixturea8f"
    let dir = tempDir()

    private func engine(_ configure: (inout Config) -> Void = { _ in }) throws -> Engine {
        let at = now
        return try makeQAEngine(dir: dir, host: host, topic: topic, topicId: topicId, now: { at }, configure: configure).0
    }

    private func steps(_ engine: Engine, _ message: Message) -> [NoticeStep] {
        engine.history.steps(for: [message])[message.id] ?? []
    }

    private func entry(topic: UUID? = nil, at: Date? = nil, what: NoticeStep.What = .dismissed) -> NoticeEntry {
        NoticeEntry(kind: "summary", title: "Messages arrived", refs: topic.map { ["topic": $0.uuidString] } ?? [:],
                    steps: [NoticeStep(at: at ?? now, what: what, who: .app)])
    }

    @Test func dispatchRecordsSurvivingActionsBeforeDeliveringEffectsAndKeepsPayloadsPrivate() async throws {
        let engine = try engine { $0.topics[0].alerts["3"] = AlertBand(show: .nothing) }
        let click = "https://example.test/\(marker)"
        let incoming = NtfyMessage(id: "m1", time: Int64(now.timeIntervalSince1970), topic: topic,
                                   title: "Title \(marker)", message: "Body \(marker)", click: click,
                                   actions: [NtfyAction(action: "view", label: marker, url: click, body: marker)],
                                   attachment: NtfyAttachment(name: "\(marker).jpg", url: click, type: "image/jpeg"))
        let raw = String(decoding: try JSONEncoder().encode(incoming), as: UTF8.self)
        let open = openLine(time: incoming.time, topic: topic)
        StubProtocol.register(host) { _, _ in [.status(200), .line(open), .line(raw)] }

        let openClick = RuleStep("builtin.openClick")
        let forward = RuleStep("builtin.publish", ["topicId": .string(topicId.uuidString), "message": .string("{message}")])
        let copy = RuleStep("builtin.copy", ["what": .string("json")])
        let command = "print -r -- \(marker); exit 7"
        try engine.updateRules {
            $0 = [Rule(name: "Example", conditions: [RuleStep("builtin.titleContains", ["needle": .string(marker)])],
                       actions: [copy, copy, openClick, openClick, forward, forward,
                                 RuleStep("builtin.runCommand", ["command": .string(command), "notifyOnFailure": .bool(false)])])]
        }
        var duringDelivery: [NoticeStep]?
        var output: CommandResult?
        var delivered: [Effect] = []
        engine.onEffects = { effects in
            delivered += effects
            for effect in effects {
                if case let .runCommand(settings, message, label, presentation) = effect {
                    duringDelivery = steps(engine, message)
                    engine.runCommand(settings, message: message, label: label, output: presentation,
                                      onFailure: { _ in Issue.record("Failure notices are disabled") }, onResult: { output = $0 })
                }
            }
        }
        defer { engine.onEffects = nil; engine.stop() }
        engine.start()
        try #require(await eventually { output != nil })
        #expect(output?.stdout.contains(marker) == true)
        #expect(output?.exitCode == 7)
        #expect(duringDelivery?.compactMap(\.code) == ["off", "copied", "opened"])
        #expect(duringDelivery?.map(\.who) == [.app, .rule, .rule])
        #expect(delivered.filter { if case .publish = $0 { true } else { false } }.count == 2)
        let stored = try #require(engine.history.message(topicId: topicId, id: "m1"))
        #expect(stored.raw.contains(marker))
        let timeline = steps(engine, stored)
        #expect(timeline.compactMap(\.code) == ["off", "copied", "opened", "command", "command"])  // nothing was sent here
        #expect(timeline.map(\.what) == [.notShown, .acted, .acted, .runStarted, .runFailed])

        // An app-owned notice can coexist with the message history without including any message fields.
        engine.ownNotices.beginNow(entry(topic: topicId))
        let contents = try String(contentsOf: dir.appendingPathComponent("notices.jsonl"), encoding: .utf8)
        #expect(!contents.contains(marker))
        #expect(contents.contains("Messages arrived"))

        var db: OpaquePointer?
        var query: OpaquePointer?
        defer { sqlite3_finalize(query); sqlite3_close(db) }
        try #require(sqlite3_open_v2(engine.store.historyURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        try #require(sqlite3_prepare_v2(db, "SELECT * FROM steps", -1, &query, nil) == SQLITE_OK)
        var checkedRows = 0
        while sqlite3_step(query) == SQLITE_ROW {
            checkedRows += 1
            for i in 0..<sqlite3_column_count(query) {
                if let value = sqlite3_column_text(query, i) { #expect(!String(cString: value).contains(marker)) }
            }
        }
        #expect(checkedRows == timeline.count)
    }

    @Test func filteredCopyLeavesNoActedStep() async throws {
        let engine = try engine {
            $0.topics[0].copyToClipboard = true
            $0.topics[0].alerts["3"] = AlertBand(show: .nothing)
        }
        let t = Int64(now.timeIntervalSince1970)
        let open = openLine(time: t, topic: topic)
        let message = ntfyLine(id: "stale-copy", time: t, topic: topic)
        StubProtocol.register(host) { _, _ in [.status(200), .line(open), .line(message)] }
        engine.onEffects = { _ in Issue.record("No effect should survive") }
        engine.start()
        defer { engine.stop() }
        #expect(engine.claimCopy(for: makeMessage(topicId: topicId, receivedAt: now.addingTimeInterval(1))))
        try #require(await eventually { engine.history.count() == 1 })
        let stored = try #require(engine.history.message(topicId: topicId, id: "stale-copy"))
        #expect(steps(engine, stored).compactMap(\.code) == ["off"])
    }

    @Test func commandTimeoutAndShortcutResultsAndUnwantedJobs() async throws {
        let timeoutCommand = CommandSettings(command: "exec /bin/sleep 10", timeoutSec: 1)
        let engine = try engine { $0.topics[0].command = timeoutCommand }
        defer { engine.stop() }
        let names = ["Example success", "Example failure", "Example timeout"]
        try engine.updateRules {
            $0 = [Rule(name: "Shortcuts", conditions: [RuleStep("builtin.titleContains", ["needle": .string("T")])],
                       actions: names.map { RuleStep("builtin.runShortcut", ["name": .string($0)]) })]
        }
        let messages = (0...4).map { makeMessage(topicId: topicId, id: "job\($0)") }
        for m in messages { engine.history.insert(m) }
        var timeoutResult: CommandResult?
        var failures: [String] = []
        engine.runCommand(timeoutCommand, message: messages[0], onFailure: { failures.append($0) }, onResult: { timeoutResult = $0 })
        #expect(steps(engine, messages[0]).isEmpty, "enqueueing has not started a job")
        for (i, name) in names.enumerated() {
            engine.runShortcut(name: name, message: messages[i + 1],
                               run: { CommandResult(exitCode: i == 0 ? 0 : 7, timedOut: i == 2, stdout: "made up", stderr: "made up") },
                               onFailure: { failures.append($0) })
        }
        engine.runShortcut(name: "Unwanted", message: messages[4],
                           run: { CommandResult(exitCode: 2, timedOut: false, stdout: "", stderr: "") },
                           onFailure: { _ in Issue.record("An unwanted job must not run") })
        try #require(await eventually { failures.count == 3 && !engine.commands.hasPendingWork })
        #expect(timeoutResult?.timedOut == true)
        #expect(steps(engine, messages[0]).compactMap(\.code) == ["command", "timeout"])
        #expect(steps(engine, messages[1]).map(\.what) == [.runStarted])
        #expect(steps(engine, messages[2]).compactMap(\.code) == ["shortcut", "shortcut"])
        #expect(steps(engine, messages[3]).compactMap(\.code) == ["shortcut", "timeout"])
        #expect(steps(engine, messages[4]).isEmpty)
        for message in messages.prefix(4) {
            #expect(steps(engine, message).allSatisfy { $0.who == .rule && $0.name == nil })
        }
    }

    @Test func clearNoticesWithMessagesAndCallBeforeDeletionIncludingTopicRemoval() throws {
        let engine = try engine {
            $0.topics.append(TopicConfig(id: other, serverId: $0.servers[0].id, topic: "other", label: "Other"))
            for i in $0.topics.indices { $0.topics[i].enabled = false }
        }
        let first = makeMessage(topicId: topicId)
        let second = makeMessage(topicId: other)
        for m in [first, second] { engine.history.insert(m) }
        let notices = [entry(topic: topicId), entry(topic: other), entry()]
        for notice in notices { engine.ownNotices.beginNow(notice) }
        var before: [(Int, Int)] = []
        engine.onHistoryCleared = { before.append((engine.history.count(), engine.ownNotices.loadNow().entries.count)) }
        defer { engine.onHistoryCleared = nil; engine.stop() }
        #expect(engine.clearHistory(topicId: topicId))
        #expect(engine.history.count() == 1)
        #expect(Set(engine.ownNotices.loadNow().entries.map(\.id)) == Set(notices.dropFirst().map(\.id)))
        try engine.removeTopic(other)
        #expect(engine.history.count() == 0)
        #expect(engine.ownNotices.loadNow().entries.map(\.id) == [notices[2].id])
        #expect(engine.clearHistory(topicId: nil))
        #expect(engine.ownNotices.loadNow().entries.isEmpty)
        #expect(before.map { $0.0 } == [2, 1, 0])
        #expect(before.map { $0.1 } == [3, 2, 1])
    }

    @Test func clearReturnsFalseForEitherStorageFailure() throws {
        let engine = try engine { $0.topics[0].enabled = false }
        let notice = entry(topic: topicId)
        engine.ownNotices.beginNow(notice)
        engine.history.close()
        #expect(!engine.clearHistory(topicId: topicId))
        #expect(engine.ownNotices.loadNow().entries.isEmpty)

        let secondDir = tempDir()
        let (another, _) = try makeQAEngine(dir: secondDir, host: host, topic: topic, topicId: topicId)
        let file = secondDir.appendingPathComponent("notices.jsonl")
        try Data("{\"notices\":2}\n".utf8).write(to: file)
        another.history.insert(makeMessage(topicId: topicId))
        #expect(!another.clearHistory(topicId: nil))
        #expect(another.history.count() == 0)
        #expect(try String(contentsOf: file, encoding: .utf8) == "{\"notices\":2}\n")
    }

    @Test func onlyStartInterruptsAndTrimsAndApplyRetentionRefreshes() async throws {
        let engine = try engine {
            $0.topics[0].enabled = false
            $0.topics[0].retention = Retention(count: 1, days: 7)
            var second = TopicConfig(id: other, serverId: $0.servers[0].id, topic: "other", label: "Other")
            second.enabled = false
            second.retention.days = 45
            $0.topics.append(second)
        }
        let t = Int64(now.timeIntervalSince1970)
        let first = makeMessage(topicId: topicId, id: "first", time: t)
        let older = makeMessage(topicId: topicId, id: "older", time: t - 1)
        let otherMessage = makeMessage(topicId: other, id: "other", time: t - 40 * 86_400)
        for m in [first, older, otherMessage] { engine.history.insert(m) }
        let before = engine.historyChanges
        engine.record(NoticeStep(at: now, what: .shown, who: .app, code: "popup"), topicId: topicId, id: "first")
        #expect(engine.historyChanges == before + 1)
        let open = entry(topic: topicId, what: .shown)
        let recent = entry(topic: other, at: now.addingTimeInterval(-40 * 86_400))
        let expired = entry(at: now.addingTimeInterval(-46 * 86_400), what: .shown)
        // Quitting takes no banner out of Notification Center, and "later" has its own date.
        var banner = entry(what: .shown), later = entry(what: .snoozed)
        banner.steps[0].code = "banner"
        later.steps[0].until = now.addingTimeInterval(86_400)
        for notice in [open, recent, expired, banner, later] { engine.ownNotices.beginNow(notice) }

        _ = try CLIState.saved(directory: dir)
        let anotherStore = try HistoryStore(url: engine.store.historyURL)
        #expect(anotherStore.steps(for: [first])[first.id]?.map(\.what) == [.shown])
        anotherStore.close()
        #expect(engine.ownNotices.loadNow().entries.count == 5)
        engine.start()
        defer { engine.stop() }
        #expect(steps(engine, first).map(\.what) == [.shown, .interrupted])
        // Off the main thread: the file's lock can be busy.
        #expect(await eventually { engine.ownNotices.loadNow().entries.first { $0.id == open.id }?.steps.count == 2 })
        let own = engine.ownNotices.loadNow().entries
        #expect(Set(own.map(\.id)) == [open.id, recent.id, banner.id, later.id])
        #expect(own.first(where: { $0.id == open.id })?.steps.map(\.what) == [.shown, .interrupted])
        #expect(own.first(where: { $0.id == banner.id })?.steps.count == 1)
        #expect(own.first(where: { $0.id == later.id })?.steps.count == 1)
        #expect(engine.history.message(topicId: topicId, id: "older") == nil)
        engine.history.insert(older)
        let afterStart = engine.historyChanges
        engine.applyRetention(topicId: topicId)
        #expect(engine.historyChanges == afterStart + 1)
        #expect(engine.history.message(topicId: topicId, id: "older") == nil)
        #expect(engine.history.message(topicId: other, id: "other") != nil)
    }

    @Test(arguments: [200, 500]) func aForwardIsAStepOnceItWasSent(status: Int) async throws {
        let engine = try engine()
        let incoming = NtfyMessage(id: "m1", time: Int64(now.timeIntervalSince1970), topic: topic, title: "T", message: "B")
        let answer = String(decoding: try JSONEncoder().encode(NtfyMessage(id: "sent", time: incoming.time, topic: topic, message: "B")), as: UTF8.self)
        let raw = String(decoding: try JSONEncoder().encode(incoming), as: UTF8.self), open = openLine(time: incoming.time, topic: topic)
        StubProtocol.register(host) { request, _ in
            request.httpMethod == "GET" ? [.status(200), .line(open), .line(raw)] : [.status(status), .line(answer), .end]
        }
        try engine.updateRules {
            $0 = [Rule(name: "Forward", conditions: [RuleStep("builtin.titleContains", ["needle": .string("T")])], actions: [RuleStep("builtin.publish", ["topicId": .string(topicId.uuidString), "message": .string("B")])])]
        }
        var asked = 0
        engine.onEffects = { effects in
            for case let .publish(request) in effects { asked += 1; engine.enqueuePublish(request, rateKey: "rules") }
        }
        defer { engine.onEffects = nil; engine.stop() }
        engine.start()
        try #require(await eventually { asked == 1 })
        let message = try #require(engine.history.message(topicId: topicId, id: "m1"))
        if status == 200 {
            #expect(await eventually { steps(engine, message).contains { $0.code == "forwarded" } })
        } else {
            try await Task.sleep(for: .milliseconds(300))
            #expect(!steps(engine, message).contains { $0.code == "forwarded" })
        }
    }
}

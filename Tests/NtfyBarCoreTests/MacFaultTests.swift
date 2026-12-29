import Foundation
import SQLite3
import XCTest
@testable import NtfyBarCore

final class MacFaultTests: XCTestCase {
    func testMalformedAndDetachedScopesStayRestrictedWhenEnabled() throws {
        let missing = UUID()
        var rules = try ["null", "42", "[false,\"invalid\"]"].map { json in
            try JSONDecoder().decode(Rule.self, from: Data("{\"topicIds\":\(json)}".utf8))
        }
        rules.append(Rule(name: "Removed", topicIds: [missing]))
        RulesFile.detachTopic(missing, from: &rules)
        for rule in rules {
            XCTAssertFalse(rule.enabled)
            XCTAssertFalse(rule.topicIds.isEmpty, "Enabling a damaged scope must not match every topic")
        }
        XCTAssertEqual(rules.last?.topicIds, [missing])
    }
}

@MainActor
extension MacFaultTests {
    func testWaitingCommandIsDroppedAfterItsRuleIsDisabled() async throws {
        let (engine, _) = try makeQAEngine(dir: tempDir(), host: uniqueHost(), topic: "example", topicId: UUID())
        defer { engine.stop() }
        let topic = engine.config.topics[0]
        let settings = CommandSettings(command: "printf ran")
        try engine.updateRules { $0 = [Rule(name: "Run", topicIds: [topic.id],
            actions: [RuleStep("builtin.runCommand", ["command": .string(settings.command)])])] }
        let release = blockCommands(engine, topicId: topic.id)
        var ran = false
        engine.runCommand(settings, message: makeMessage(topicId: topic.id), onFailure: { _ in }) { _ in ran = true }
        try engine.updateRules { $0[0].enabled = false }
        release.set()
        let drained = await eventually { !engine.commands.hasPendingWork }
        XCTAssertTrue(drained)
        XCTAssertFalse(ran, "The disabled rule's waiting command ran")
    }

    func testDamagedHistoryIsArchivedAndStartsAfterSavedCursor() async throws {
        let dir = tempDir(), host = uniqueHost(), topicId = UUID()
        let time = Int64(Date().timeIntervalSince1970)
        let store = ConfigStore(directory: dir)
        let damaged = Data(String(repeating: "damaged database\n", count: 200).utf8)
        try damaged.write(to: store.historyURL)
        StubProtocol.register(host) { _, _ in [.status(200)] }
        let (engine, _) = try makeQAEngine(dir: dir, host: host, topic: "example", topicId: topicId, cursor: time)
        engine.start()
        defer { engine.stop() }
        let archived = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("history.corrupt-") && $0.pathExtension == "sqlite" })
        XCTAssertEqual(try Data(contentsOf: archived), damaged)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: archived.path)[.posixPermissions] as? Int, 0o600)
        let connected = await eventually { !StubProtocol.requests(host).isEmpty }
        XCTAssertTrue(connected)
        XCTAssertEqual(StubProtocol.requests(host).first.flatMap(since), time + 1)
        engine.stop()
        XCTAssertEqual(store.loadState().lastEventTime.values.first, time + 1, "The start after this one asked for the old message again")
    }

    func testOrphanedWALIsKept() async throws {
        let store = ConfigStore(directory: tempDir()), wal = Data("made-up WAL".utf8)
        try wal.write(to: URL(fileURLWithPath: store.historyURL.path + "-wal"))
        let copy = try XCTUnwrap(HistoryStore(url: store.historyURL).damagedCopy)
        XCTAssertEqual(try Data(contentsOf: copy), wal)
        XCTAssertTrue(copy.lastPathComponent.hasPrefix("history.corrupt-"))
    }

    func testEmptyHistoryArchivesBothSidecarsBeforeOpening() async throws {
        let store = ConfigStore(directory: tempDir())
        let wal = Data("made-up WAL".utf8), shm = Data("made-up SHM".utf8)
        try Data().write(to: store.historyURL)
        try wal.write(to: URL(fileURLWithPath: store.historyURL.path + "-wal"))
        try shm.write(to: URL(fileURLWithPath: store.historyURL.path + "-shm"))

        let history = try HistoryStore(url: store.historyURL)
        let archive = try XCTUnwrap(history.damagedCopy)
        XCTAssertEqual(try Data(contentsOf: archive), Data())
        for (suffix, original) in [("-wal", wal), ("-shm", shm)] {
            let copy = URL(fileURLWithPath: archive.path + suffix)
            XCTAssertEqual(try Data(contentsOf: copy), original)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int, 0o600)
        }
        XCTAssertEqual(history.insert(makeMessage(topicId: UUID())), .inserted)
    }

    func testHistoryArchiveFailureLeavesOriginalFiles() async throws {
        let store = ConfigStore(directory: tempDir())
        let fm = FileManager.default
        let wal = URL(fileURLWithPath: store.historyURL.path + "-wal")
        let originalWAL = Data("made-up WAL".utf8)
        try Data().write(to: store.historyURL)
        try originalWAL.write(to: wal)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: store.directory.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.directory.path) }

        XCTAssertThrowsError(try HistoryStore(url: store.historyURL))
        XCTAssertEqual(try Data(contentsOf: store.historyURL), Data())
        XCTAssertEqual(try Data(contentsOf: wal), originalWAL)
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: store.directory.path).contains { $0.hasPrefix("history.corrupt-") })
    }

    func testBusyHistoryLeavesOriginalInPlace() async throws {
        let store = ConfigStore(directory: tempDir())
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(store.historyURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE fixture (id INTEGER); BEGIN EXCLUSIVE", nil, nil, nil), SQLITE_OK)
        let original = try Data(contentsOf: store.historyURL)
        XCTAssertThrowsError(try HistoryStore(url: store.historyURL))
        XCTAssertEqual(try Data(contentsOf: store.historyURL), original)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: store.directory.path)
            .contains { $0.hasPrefix("history.corrupt-") })
    }

    func testTerminationResumesOnlyWaitingCommandsOnce() async throws {
        let store = ConfigStore(directory: tempDir()), topicId = UUID()
        let settings = CommandSettings(command: "printf resumed")
        let (engine, _) = try makeQAEngine(dir: store.directory, host: uniqueHost(), topic: "ntfybar-9f3a1c7b2e", topicId: topicId, configure: {
            $0.topics[0].command = settings
        })
        let time = Int64(Date().timeIntervalSince1970)
        let message = makeMessage(topicId: topicId, id: "waiting", time: time, receivedAt: Date(timeIntervalSince1970: Double(time)))
        XCTAssertEqual(engine.history.insert(message), .inserted)
        let release = blockCommands(engine, topicId: topicId)
        defer { release.set(); engine.stop() }
        var ran = false
        let output = CommandOutput(copy: true)
        engine.runCommand(settings, message: message, label: "Saved label", output: output, onFailure: { _ in }) { _ in ran = true }
        XCTAssertTrue(engine.beginTermination())
        await engine.finishTermination(timeout: .milliseconds(20))

        let resumed = try Engine(store: store, session: StubProtocol.session())
        var effects: [Effect] = []
        resumed.onEffects = {
            XCTAssertTrue(store.loadState().waitingCommands.isEmpty)
            effects += $0
        }
        resumed.start()
        resumed.stop()
        XCTAssertEqual(effects, [.runCommand(settings, message, label: "Saved label", output: output)])
        let again = try Engine(store: store, session: StubProtocol.session())
        again.onEffects = { effects += $0 }
        again.start()
        defer { again.stop() }
        XCTAssertEqual(effects.count, 1)
        release.set()
        let drained = await eventually { !engine.commands.hasPendingWork }
        XCTAssertTrue(drained)
        XCTAssertFalse(ran, "Only the next instance may start the waiting command")
    }

    func testDeadForwardTargetLeavesSourceNotification() async throws {
        let (engine, _) = try makeQAEngine(dir: tempDir(), host: uniqueHost(), topic: "example", topicId: UUID())
        let source = engine.config.topics[0]
        let targetId = UUID()
        let dead = ServerConfig(url: "invalid")
        var target = TopicConfig(id: targetId, serverId: dead.id, topic: "send-only", label: "Forward")
        target.enabled = false
        try engine.updateRules { $0 = [Rule(name: "Forward", topicIds: [source.id],
            conditions: [RuleStep("builtin.titleContains", ["needle": .string("T")])],
            actions: [RuleStep("builtin.publish", ["topicId": .string(targetId.uuidString), "message": .string("forward")])],
            skipTopicDefaults: true)] }
        var config = engine.config
        config.servers.append(dead)
        config.topics.append(target)
        let message = makeMessage(topicId: source.id)
        XCTAssertEqual(engine.dispatcher.handle(message, config: config, now: Date()), [.notify(message, label: "Demo")])
        config.topics[1].serverId = source.serverId
        XCTAssertEqual(engine.dispatcher.handle(message, config: config, now: Date()),
                       [.publish(PublishRequest(topicId: targetId, message: "forward"))])
    }

    func testMovedTopicMakesOldPopupStaleAndScopesPluginHistory() async throws {
        let host = uniqueHost(), topicId = UUID(), topicName = "example"
        let time = Int64(Date().timeIntervalSince1970)
        let (engine, _) = try makeQAEngine(dir: tempDir(), host: host, topic: topicName, topicId: topicId)
        defer { engine.stop() }
        try installLocalPlugin(engine, permissions: ["ui", "clipboard.write", "history.read"], script: """
            function act(ctx) { }
            function onPopupAction(ctx) { ntfy.copy('clicked'); }
            function check(ctx) {
                const rows = ntfy.history({limit:2});
                return rows.length === 2 && rows[0].message === 'trigger' && rows[1].message === 'earlier';
            }
            """)
        engine.stop()
        StubProtocol.register(host) { _, _ in
            [.status(200), .line(openLine(time: time, topic: topicName)),
             .line(ntfyLine(id: "old-server", time: time + 10, topic: topicName, message: "other server"))]
        }
        engine.start()
        let received = await eventually { engine.history.message(topicId: topicId, id: "old-server") != nil }
        XCTAssertTrue(received)
        let package = try XCTUnwrap(engine.plugins.package(pluginID))
        let ref = PopupContent.PluginRef(pluginId: pluginID, source: package.source.key, state: .null)
        try engine.update {
            let replacement = ServerConfig(url: "https://\(uniqueHost())")
            $0.servers.append(replacement)
            $0.topics[0].serverId = replacement.id
        }
        XCTAssertEqual(engine.pluginPopupAction(ref, buttonId: "button", topicId: topicId, messageId: "old-server"), .stale)

        let arrival = Date().addingTimeInterval(5)
        for (id, name, age, body) in [("right", topicName, 0.0, "earlier"), ("old-name", "renamed", 0.1, "other name"),
                                       ("trigger", topicName, 0.2, "trigger"), ("later", topicName, 0.3, "later")] {
            let raw = ntfyLine(id: id, time: time + 2, topic: name, message: body)
            let wire = try JSONDecoder().decode(NtfyMessage.self, from: Data(raw.utf8))
            XCTAssertEqual(engine.history.insert(Message(topicId: topicId, ntfy: wire, receivedAt: arrival.addingTimeInterval(age),
                                                         isCatchUp: false, raw: raw)), .inserted)
        }
        let m = try XCTUnwrap(engine.history.message(topicId: topicId, id: "trigger"))
        let ctx = ProviderContext(message: m, topic: engine.config.topics[0], config: engine.config)
        let runtime = try XCTUnwrap(engine.plugins.runtime(pluginID))
        XCTAssertTrue(try runtime.condition("check", ctx: ctx, params: [:]), "Only earlier messages from the topic's current feed belong in plugin history")
        var buttonCopies: [String] = []
        engine.onCopy = { buttonCopies.append($0) }
        let later = try XCTUnwrap(engine.history.message(topicId: topicId, id: "later"))
        XCTAssertTrue(engine.claimCopy(for: later))
        XCTAssertEqual(engine.pluginPopupAction(ref, buttonId: "button", topicId: topicId, messageId: "trigger"), .close)
        XCTAssertEqual(buttonCopies, ["clicked"])
        XCTAssertEqual(engine.history(topicId: topicId, before: nil, after: nil, limit: 10).count, 5)
    }

    func testInterruptedTextIsRetriedAfterRestart() async throws {
        let host = uniqueHost(), topicId = UUID()
        let time = Int64(Date().timeIntervalSince1970)
        let release = Flag()
        stubClip(host: host, time: time, release: release)
        let (engine, _) = try makeQAEngine(dir: tempDir(), host: host, topic: "example", topicId: topicId, configure: {
            $0.topics[0].copyToClipboard = true
        })
        engine.start()
        let requested = await eventually { StubProtocol.requests(host).contains { $0.url?.path == "/clip.txt" } }
        XCTAssertTrue(requested)
        engine.stop()
        let next = try Engine(store: engine.store, session: StubProtocol.session())
        let log = EffectLog()
        next.onEffects = { log.all += $0 }
        next.start()
        defer { next.stop(); release.set() }
        release.set()
        let recovered = await eventually(timeout: 2) { log.copies == ["full text"] }
        XCTAssertTrue(recovered, "The stored clip was deduped but its text was never dispatched")
    }

    /// A crash, not a quit: nothing is saved by the end of the app.
    func testCommandsBehindALongTextSurviveACrash() async throws {
        let host = uniqueHost(), topicId = UUID(), time = Int64(Date().timeIntervalSince1970), release = Flag()
        stubClip(host: host, time: time, release: release, later: true)
        let settings = CommandSettings(command: "printf ran")
        let (engine, _) = try makeQAEngine(dir: tempDir(), host: host, topic: "example", topicId: topicId, configure: {
            $0.topics[0].copyToClipboard = true
            $0.topics[0].command = settings
        })
        engine.onEffects = { [weak engine] in
            for case let .runCommand(s, m, _, _) in $0 { engine?.runCommand(s, message: m, onFailure: { _ in }) }
        }
        engine.start()
        defer { release.set(); engine.stop() }
        let held = await eventually { engine.store.loadState().waitingCommands.map(\.messageId) == ["later"] }
        XCTAssertTrue(held)

        // The next start: both are handled, and the older text does not replace the newer copy.
        let log = EffectLog()
        let next = try Engine(store: engine.store, session: StubProtocol.session())
        next.onEffects = { log.all += $0 }
        next.start()
        defer { next.stop() }
        release.set()
        let done = await eventually(timeout: 2) { log.notified == ["clip"] }
        XCTAssertTrue(done)
        let commands = log.all.compactMap { if case let .runCommand(_, m, _, _) = $0 { m.ntfy.id } else { nil } }
        XCTAssertEqual(commands.sorted(), ["clip", "later"])
        XCTAssertTrue(log.copies.isEmpty, "The older text replaced the newer copy")
    }

    func testWaitingCommandKeepsItsDownloadedTextAndItsServer() async throws {
        let topicId = UUID(), settings = CommandSettings(command: "printf ran"), store = ConfigStore(directory: tempDir())
        let (engine, _) = try makeQAEngine(dir: store.directory, host: uniqueHost(), topic: "example", topicId: topicId, configure: {
            $0.topics[0].command = settings
        })
        engine.stop()
        let time = Int64(Date().timeIntervalSince1970)
        let raw = ntfyLine(id: "clip", time: time, topic: "example", message: "preview",
                           extra: ["attachment": ["name": "clip.txt", "type": "text/plain", "url": "https://files.example/clip.txt"]])
        let wire = try JSONDecoder().decode(NtfyMessage.self, from: Data(raw.utf8))
        let server = engine.config.servers[0].baseURL?.absoluteString
        XCTAssertEqual(engine.history.insert(Message(topicId: topicId, ntfy: wire, receivedAt: Date(), isCatchUp: false, raw: raw, server: server)), .inserted)
        var state = store.loadState()
        state.waitingCommands = [.init(topicId: topicId, messageId: "clip", label: "Demo", settings: settings, text: "the whole text")]
        func bodies() throws -> [String] {
            try store.saveState(state)
            let next = try Engine(store: store, session: StubProtocol.session())
            var bodies: [String] = []
            next.onEffects = { for case let .runCommand(_, m, _, _) in $0 { bodies.append(m.body + (m.ntfy.attachment == nil ? "" : " + file")) } }
            next.start()
            next.stop()
            return bodies
        }
        XCTAssertEqual(try bodies(), ["the whole text"])
        try engine.update { $0.servers[0].url = "https://\(uniqueHost())" }
        XCTAssertEqual(try bodies(), [], "A message of the earlier server ran the command of the present one")
    }

    func testOldWaitingWorkCountsAsMissedWithoutRunning() async throws {
        let clock = QAClock()
        let topicId = UUID(), host = uniqueHost()
        let (engine, _) = try makeQAEngine(dir: tempDir(), host: host, topic: "ntfybar-9f3a1c7b2e", topicId: topicId)
        let settings = CommandSettings(command: "printf stale")
        let time = Int64(clock.now.timeIntervalSince1970)
        let raw = ntfyLine(id: "old-clip", time: time, topic: "ntfybar-9f3a1c7b2e", extra: [
            "attachment": ["name": "clip.txt", "type": "text/plain", "url": "https://\(host)/clip.txt"]
        ])
        let wire = try JSONDecoder().decode(NtfyMessage.self, from: Data(raw.utf8))
        let clip = Message(topicId: topicId, ntfy: wire, receivedAt: clock.now, isCatchUp: false, raw: raw)
        XCTAssertEqual(engine.history.insert(clip, waiting: true), .inserted)
        XCTAssertEqual(engine.history.insert(makeMessage(topicId: topicId, id: "old-command", time: time, receivedAt: clock.now)), .inserted)
        var state = engine.store.loadState()
        state.waitingCommands = [.init(topicId: topicId, messageId: "old-command", label: "Demo", settings: settings)]
        try engine.store.saveState(state)

        clock.advance(by: Double(StreamURL.liveGraceSec) + 1)
        let restarted = try Engine(store: engine.store, session: StubProtocol.session(), catchUpDebounce: 0, now: { clock.now })
        let log = EffectLog()
        restarted.onEffects = { log.all += $0 }
        restarted.start()
        defer { restarted.stop() }
        let summarized = await eventually { log.summaries == [2] }
        XCTAssertTrue(summarized)
        XCTAssertEqual(log.all.count, 1)
        XCTAssertTrue(restarted.history.waitingMessages().isEmpty)
        XCTAssertFalse(StubProtocol.requests(host).contains { $0.url?.path == "/clip.txt" })
        XCTAssertTrue(engine.store.loadState().waitingCommands.isEmpty)
    }

    func testIncompleteConfigKeepsRunningSettingsAndIsBackedUpOnSave() async throws {
        let (engine, _) = try makeQAEngine(dir: tempDir(), host: uniqueHost(), topic: "example", topicId: UUID())
        defer { engine.stop() }
        let original = engine.config
        let data = try Data(contentsOf: engine.store.configURL)
        let full = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases: [(String, (inout [String: Any]) -> Void)] = [
            ("missing servers", { $0["servers"] = nil }),
            ("missing topics", { $0["topics"] = nil }),
            ("invalid address", { $0["servers"] = [["id": original.servers[0].id.uuidString, "url": "invalid"]] }),
            ("missing topic ID", { $0["topics"] = [["serverId": original.servers[0].id.uuidString, "topic": "example"]] }),
            ("invalid topic name", { $0["topics"] = [["id": original.topics[0].id.uuidString, "serverId": original.servers[0].id.uuidString, "topic": "bad/name"]] }),
            ("unreadable server ID", { $0["topics"] = [["id": original.topics[0].id.uuidString, "serverId": false, "topic": "example"]] })
        ]
        var lastBad = Data()
        for (name, mutate) in cases {
            try data.write(to: engine.store.configURL)
            engine.reloadFromDisk()
            var object = full
            mutate(&object)
            lastBad = try JSONSerialization.data(withJSONObject: object)
            try lastBad.write(to: engine.store.configURL)
            engine.reloadIfChangedOnDisk()
            XCTAssertEqual(engine.config, original, name)
        }
        try engine.update { $0.topics[0].label = "Edited" }
        let backups = try FileManager.default.contentsOfDirectory(at: engine.store.directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("config.corrupt-") }
        XCTAssertEqual(try backups.map { try Data(contentsOf: $0) }, [lastBad])

        var valid = full
        var topics = try XCTUnwrap(full["topics"] as? [[String: Any]])
        topics.append(["topic": "new-topic", "serverId": original.servers[0].id.uuidString])
        valid["topics"] = topics
        try JSONSerialization.data(withJSONObject: valid).write(to: engine.store.configURL)
        engine.reloadIfChangedOnDisk()
        XCTAssertEqual(engine.config.topics.map(\.topic), ["example", "new-topic"])
        topics[1]["label"] = "Second edit"
        valid["topics"] = topics
        try JSONSerialization.data(withJSONObject: valid).write(to: engine.store.configURL)
        engine.reloadIfChangedOnDisk()
        XCTAssertEqual(engine.config.topics.last?.label, "Second edit", "An entry without an id can be edited again")
        valid["topics"] = [[String: Any]]()
        try JSONSerialization.data(withJSONObject: valid).write(to: engine.store.configURL)
        engine.reloadIfChangedOnDisk()
        XCTAssertTrue(engine.config.topics.isEmpty)
    }

    func testRemovedLocalFolderRequiresConsentAndArchivesOldStorage() async throws {
        let (engine, _) = try makeQAEngine(dir: tempDir(), host: uniqueHost(), topic: "example", topicId: UUID())
        defer { engine.stop() }
        let root = try installLocalPlugin(engine, permissions: ["storage"], script: "function act(ctx) {}")
        let storage = PluginStorage(directory: engine.pluginDataDirectory, pluginId: pluginID)
        try storage.set("key", .string("old"))
        try engine.removePluginFolder(root.path)
        XCTAssertNil(engine.config.plugins.grants[pluginID])
        try engine.update { $0.plugins.localFolders = [root.path] }
        engine.reloadPlugins()
        let package = try XCTUnwrap(engine.plugins.package(pluginID))
        XCTAssertEqual(package.state, .needsConsent)
        try engine.consent(to: package)
        XCTAssertNil(PluginStorage(directory: engine.pluginDataDirectory, pluginId: pluginID).get("key"))
        let archive = PluginStorage.previousFile(in: engine.pluginDataDirectory, pluginId: pluginID)
        XCTAssertEqual(try JSONDecoder().decode(Params.self, from: Data(contentsOf: archive))["key"], .string("old"))
    }

    func testFailedInstallConsentRestoresPackageAndStorage() async throws {
        let (engine, _) = try makeQAEngine(dir: tempDir(), host: uniqueHost(), topic: "example", topicId: UUID())
        defer { engine.stop() }
        let market = "https://market.example/index.json"
        let old = try preparedPlugin(version: "1.0.0", market: market)
        try engine.install(old)
        let destination = engine.store.pluginsDirectory.appendingPathComponent(pluginID)
        // Withdraw the grant so the failing install also has storage to archive.
        try engine.update { $0.plugins.grants[pluginID] = nil }
        try PluginStorage(directory: engine.pluginDataDirectory, pluginId: pluginID).set("key", .string("old"))

        let config = engine.store.configURL
        try FileManager.default.removeItem(at: config)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: false)
        let replacement = try preparedPlugin(version: "2.0.0", market: market)
        XCTAssertThrowsError(try engine.install(replacement))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("plugin.json")), old.files["plugin.json"])
        XCTAssertEqual(PluginStorage(directory: engine.pluginDataDirectory, pluginId: pluginID).get("key"), .string("old"))
    }

    func testPluginPublishReportsRefusalsAtTheCall() async throws {
        let host = uniqueHost()
        StubProtocol.register(host) { request, _ in
            request.httpMethod == "POST" ? [.status(200), .end] : [.status(200)]
        }
        let (engine, _) = try makeQAEngine(dir: tempDir(), host: host, topic: "example", topicId: UUID())
        defer { engine.stop() }
        try installLocalPlugin(engine, permissions: ["publish"], script: """
            function act(ctx) { }
            function send(ctx) { return ntfy.publish({topicId:ctx.topic.id, message:'example'}); }
            """)
        let topic = engine.config.topics[0]
        let m = makeMessage(topicId: topic.id)
        let ctx = ProviderContext(message: m, topic: topic, config: engine.config)
        var invalid = engine.config
        invalid.servers[0].url = ""
        try engine.update { $0 = invalid }
        var runtime = try XCTUnwrap(engine.plugins.runtime(pluginID))
        XCTAssertFalse(try runtime.condition("send", ctx: ctx, params: [:]), "An invalid destination cannot be accepted")
        try engine.update { $0.servers[0].url = "https://\(host)" }
        runtime = try XCTUnwrap(engine.plugins.runtime(pluginID))
        for _ in 0..<10 { XCTAssertTrue(try runtime.condition("send", ctx: ctx, params: [:])) }
        XCTAssertFalse(try runtime.condition("send", ctx: ctx, params: [:]), "The 11th publish was refused")
        let sent = await eventually { StubProtocol.requests(host).filter { $0.httpMethod == "POST" }.count == 10 }
        XCTAssertTrue(sent)
    }

    func testLongTextHoldsCommandOrderWithoutHoldingAlerts() async throws {
        let host = uniqueHost(), topicId = UUID()
        let time = Int64(Date().timeIntervalSince1970)
        let release = Flag()
        stubClip(host: host, time: time, release: release, later: true)
        let (engine, _) = try makeQAEngine(dir: tempDir(), host: host, topic: "example", topicId: topicId, configure: {
            $0.topics[0].copyToClipboard = true
            $0.topics[0].command = CommandSettings(command: "printf ran")
        })
        let log = EffectLog()
        var completed: [String] = []
        engine.onEffects = { effects in
            log.all += effects
            for case let .runCommand(settings, m, _, _) in effects {
                engine.runCommand(settings, message: m, onFailure: { _ in }) { _ in completed.append(m.ntfy.id) }
            }
        }
        engine.start()
        defer { release.set(); engine.onEffects = nil; engine.stop() }
        let notified = await eventually { log.notified == ["later"] }
        XCTAssertTrue(notified)
        XCTAssertEqual(log.copies, ["later"])
        release.set()
        let ran = await eventually { completed.count == 2 }
        XCTAssertTrue(ran)
        XCTAssertEqual(completed, ["clip", "later"])
    }

    func testLatePluginCopyDoesNotReplaceNewerCopy() async throws {
        let host = uniqueHost(), topicId = UUID()
        let time = Int64(Date().timeIntervalSince1970)
        let release = Flag()
        let (engine, log) = try makeQAEngine(dir: tempDir(), host: host, topic: "example", topicId: topicId, configure: {
            $0.topics[0].copyToClipboard = true
        })
        try installLocalPlugin(engine, permissions: ["clipboard.write"], script: "function act(ctx) { ntfy.copy('older plugin copy'); }")
        try engine.updateRules { $0 = [Rule(name: "Clip", conditions: [RuleStep("builtin.titleContains", ["needle": .string("Clip")])],
            actions: [RuleStep(pluginID + ".act")])] }
        var pluginCopies: [String] = []
        engine.onCopy = { pluginCopies.append($0) }
        engine.stop()
        stubClip(host: host, time: time, release: release, later: true)
        engine.start()
        defer { release.set(); engine.stop() }
        let copied = await eventually { log.copies == ["later"] }
        XCTAssertTrue(copied)
        release.set()
        let handled = await eventually { log.notified.contains("clip") }
        XCTAssertTrue(handled)
        XCTAssertTrue(pluginCopies.isEmpty, "An older plugin copy replaced a later automatic copy")
    }

    func testMarketplaceKeepsValidRowsWhenOtherRowsAreBroken() async throws {
        let host = uniqueHost()
        let prepared = try preparedPlugin(version: "1.0.0", market: "https://\(host)/index.json")
        let valid = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(prepared.entry)) as? [String: Any])
        var invalid = valid
        invalid["id"] = "invalid"
        let data = try JSONSerialization.data(withJSONObject: ["plugins": [false, invalid, valid]])
        StubProtocol.register(host) { _, _ in [.status(200), .data(data), .end] }
        let index = try await Marketplace.fetchIndex(URL(string: prepared.marketplaceURL)!, session: StubProtocol.session())
        XCTAssertEqual(index.plugins, [prepared.entry])
    }

    private var pluginID: String { "com.example.mac-fault" }

    @discardableResult
    private func installLocalPlugin(_ engine: Engine, permissions: [String], script: String) throws -> URL {
        let root = tempDir()
        _ = try writePackage(root, id: pluginID, permissions: permissions, script: script)
        try engine.update { $0.plugins.localFolders = [root.path] }
        engine.reloadPlugins()
        try engine.consent(to: XCTUnwrap(engine.plugins.package(pluginID)))
        return root
    }

    private func preparedPlugin(version: String, market: String) throws -> PreparedInstall {
        let folder = try writePackage(tempDir(), id: pluginID, version: version)
        let files = try Dictionary(uniqueKeysWithValues: ["plugin.json", "main.js"].map {
            ($0, try Data(contentsOf: folder.appendingPathComponent($0)))
        })
        let manifest = try JSONDecoder().decode(PluginManifest.self, from: XCTUnwrap(files["plugin.json"]))
        let entry = MarketplaceEntry(id: pluginID, name: "Example", description: "", version: version, permissions: [],
                                     source: .init(type: "github", repo: "example/plugins", ref: "main", path: "example"),
                                     files: files.mapValues(Marketplace.sha256Hex))
        return PreparedInstall(entry: entry, manifest: manifest, files: files, marketplaceURL: market)
    }

    private func blockCommands(_ engine: Engine, topicId: UUID) -> Flag {
        let release = Flag()
        engine.commands.enqueue(.init(topicId: topicId, run: {
            while !release.value { try? await Task.sleep(for: .milliseconds(5)) }
            return CommandResult(exitCode: 0, timedOut: false, stdout: "", stderr: "")
        }, onDone: { _ in }))
        return release
    }

    private func stubClip(host: String, time: Int64, release: Flag, later: Bool = false) {
        StubProtocol.register(host) { request, _ in
            if request.url?.path == "/clip.txt" {
                return [.until { release.value }, .status(200), .data(Data("full text".utf8)), .end]
            }
            let topic = "example"
            var steps: [StubProtocol.Step] = [.status(200), .line(openLine(time: time, topic: topic)),
                .line(ntfyLine(id: "clip", time: time, topic: topic, title: "Clip", extra: [
                    "attachment": ["name": "clip.txt", "type": "text/plain", "size": 9, "url": "https://\(host)/clip.txt"]
                ]))]
            if later { steps.append(.line(ntfyLine(id: "later", time: time + 1, topic: topic, message: "later"))) }
            return steps
        }
    }
}

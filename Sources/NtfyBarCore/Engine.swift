import Foundation
import Network
import Observation

/// Wires config → one stream per server → history (dedupe) → dispatcher → effects.
/// The app target observes it and performs the effects; tests drive it with a stubbed URLSession.
@Observable
@MainActor
public final class Engine {
    public private(set) var config: Config
    public private(set) var streamStates: [UUID: NtfyStream.State] = [:]
    public private(set) var unread: [UnreadCount] = []
    public var unreadCount: Int { unread.reduce(0) { $0 + $1.count } }
    public private(set) var recent: [Message] = []
    /// Goes up with every change in the history: a list that shows it reloads.
    public private(set) var historyChanges = 0
    /// The topics Settings leaves out of the bell's panel.
    public var hiddenInPanel: Set<UUID> { Set(config.topics.filter { !$0.inPanel }.map(\.id)) }
    /// The number on the bell: what the panel lists.
    public var panelUnread: [UnreadCount] {
        let hidden = hiddenInPanel
        return unread.filter { !hidden.contains($0.topicId) }
    }

    public private(set) var rules: RulesFile
    public private(set) var pluginPackages: [PluginManager.Package] = []
    /// What the 1.4 migration changed at this launch (empty = nothing, or no migration).
    public private(set) var migrationNotes: [String] = []
    public var damagedHistory: URL? { history.damagedCopy }

    @ObservationIgnored public let store: ConfigStore
    @ObservationIgnored public let history: HistoryStore
    @ObservationIgnored public let ownNotices: NoticeHistory
    @ObservationIgnored public let dispatcher: Dispatcher
    @ObservationIgnored public var onEffects: (([Effect]) -> Void)?
    @ObservationIgnored public var onHistoryCleared: (() -> Void)?
    @ObservationIgnored public var onServerRefusal: ((NotificationText) -> Void)?
    /// AppKit side effects for plugins (clipboard, browser), set by the app.
    @ObservationIgnored public var onCopy: ((String) -> Void)?
    @ObservationIgnored public var onOpen: ((URL) -> Void)?
    @ObservationIgnored public private(set) var plugins: PluginManager!

    @ObservationIgnored private var streams: [UUID: NtfyStream] = [:]
    @ObservationIgnored private var signatures: [UUID: String] = [:]
    @ObservationIgnored private var warnedServers: [UUID: ServerConfig] = [:]
    @ObservationIgnored private var state: StreamState
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let timing: NtfyStream.Timing
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let catchUpDebounce: Double
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var dailyTask: Task<Void, Never>?
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var seenFirstPath = false
    @ObservationIgnored private var lastReconnectAll = Date.distantPast
    @ObservationIgnored private var trailingReconnect: Task<Void, Never>?
    @ObservationIgnored public let commands = CommandQueue()
    @ObservationIgnored private let publisher: Publisher
    @ObservationIgnored private var publishLimiter = RateLimiter(limit: 10, window: 60)
    /// Echoes known by their words, before the server's answer gave the id.
    @ObservationIgnored private var echoedByWords: [String] = []

    @ObservationIgnored private var isTerminating = false
    @ObservationIgnored private var pendingWork = 0
    @ObservationIgnored private var textDownloads: [String: (message: Message, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var lastReceivedAt = Date.distantPast
    @ObservationIgnored private var lastAutomaticCopy = Date.distantPast

    public init(store: ConfigStore = ConfigStore(), session: URLSession = Engine.makeSession(),
                timing: NtfyStream.Timing = NtfyStream.Timing(), catchUpDebounce: Double = 2,
                dispatcher: Dispatcher = Dispatcher(), bundledPlugins: URL? = nil, appVersion: String = "1.1.0",
                now: @escaping @Sendable () -> Date = { Date() }) throws {
        try store.ensureDirectory()
        self.store = store
        var configData = try? Data(contentsOf: store.configURL)
        let rulesData = try? Data(contentsOf: store.rulesURL)
        var state = store.loadState()
        var loadedConfig = configData.flatMap { store.load(Config.self, from: store.configURL, data: $0) }
        if let data = configData, loadedConfig != nil {
            configData = (try? store.recordLoginOrigins(in: data, config: &loadedConfig!, known: state.logins)) ?? data
        }
        self.config = loadedConfig ?? Config()
        let history = try HistoryStore(url: store.historyURL)
        self.history = history
        ownNotices = NoticeHistory(url: store.directory.appendingPathComponent("notices.jsonl"))
        // A new history doesn't know the newest message, which the server sends again: its command would run twice.
        if history.damagedCopy != nil { state.lastEventTime = state.lastEventTime.mapValues { $0 &+ 1 } }
        self.state = state
        self.rules = rulesData.flatMap { store.load(RulesFile.self, from: store.rulesURL, data: $0) } ?? RulesFile()
        self.dispatcher = dispatcher
        self.publisher = Publisher(session: session)
        self.session = session
        self.timing = timing
        self.catchUpDebounce = catchUpDebounce
        self.now = now
        lastConfigData = configData
        lastRulesData = rulesData
        if let configData { madeUpIds = Self.madeUpIds(config, in: configData) }
        dispatcher.rules.rules = rules.rules
        plugins = PluginManager(bundledDirectory: bundledPlugins, installedDirectory: store.pluginsDirectory, appVersion: appVersion,
                                registry: dispatcher.rules.registry, host: self)
        reloadPlugins()
        if config.schemaVersion < 2 { migrateToV2() }
        if loadedConfig != nil { rememberLogins() }  // an unreadable file says nothing about them
        if history.damagedCopy != nil { saveState() }
        refreshCounters()
        lastReceivedAt = recent.first?.receivedAt ?? .distantPast
        pruneOwn()
    }

    /// One-time fold of priority-band rules into topic plans; backups only when something moved.
    /// A failed write keeps the migrated state in memory and retries at the next launch.
    private func migrateToV2() {
        let cardProviders = Set(pluginPackages.filter { $0.state == .active }.flatMap { p -> [String] in
            guard let m = p.manifest, m.popup != nil else { return [] }
            return m.providers.filter { $0.kind == "action" }.map(\.id)
        })
        var out = Migration.toV2(config: config, rules: rules, cardProviders: cardProviders)
        out.config.schemaVersion = 2
        config = out.config
        rules = out.rules
        dispatcher.rules.rules = out.rules.rules
        do {
            if !out.notes.isEmpty {
                try store.backup(store.configURL)
                try store.backup(store.rulesURL)
            }
            // Config first: if the rules write fails, the old rules still skip the new plans, so behaviour is unchanged.
            try store.saveConfig(out.config)
            if !out.notes.isEmpty { try store.saveRules(out.rules) }
        } catch {
            config.schemaVersion = 1
            Log.config.error("1.4 migration not saved, retried next launch: \(error.localizedDescription, privacy: .public)")
            return
        }
        lastConfigData = try? Data(contentsOf: store.configURL)
        lastRulesData = try? Data(contentsOf: store.rulesURL)
        migrationNotes = out.notes
        for note in out.notes { Log.config.info("1.4 migration: \(note, privacy: .private)") }
    }

    public static func makeSession() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 120
        c.timeoutIntervalForResource = 7 * 24 * 3600
        c.waitsForConnectivity = false
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c)
    }

    // MARK: lifecycle

    public func start() {
        let started = now()
        history.interruptOpen(now: started)
        resumeWaitingWork()
        applyStreams(liveWindow: true)
        purgeAll(interruptingBefore: started)
        dailyTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(24 * 3600)) }
                catch { return }
                self?.purgeAll()
            }
        }
    }

    public func stop() {
        streams.values.forEach { $0.stop() }
        saveState()
        watchTask?.cancel()
        streams.removeAll()
        signatures.removeAll()
        dailyTask?.cancel()
        pathMonitor?.cancel()
        trailingReconnect?.cancel()
        trailingReconnect = nil
    }

    private var hasPendingWork: Bool {
        pendingWork > 0 || !textDownloads.isEmpty || commands.hasPendingWork
    }

    public func beginTermination() -> Bool {
        isTerminating = true
        stop()
        flushTask?.cancel()
        if dispatcher.hasPendingCatchUp {
            let effects = dispatcher.flushCatchUp(config: config, now: now())
            if !effects.isEmpty { onEffects?(effects) }
        }
        return hasPendingWork
    }

    public func finishTermination() async {
        await finishTermination(timeout: .seconds(8))
    }

    func finishTermination(timeout: Duration) async {
        await waitForPendingWork(timeout * 0.75)
        endPendingDownloads()
        await waitForPendingWork(timeout * 0.25)  // what they started as files
        saveWaitingCommands()
    }

    public func saveWaitingCommands() {
        if let waiting = commands.takeWaiting() { state.waitingCommands = waiting }
        saveState()
    }

    private func waitForPendingWork(_ timeout: Duration) async {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while hasPendingWork, clock.now < deadline, !Task.isCancelled {
            try? await clock.sleep(until: min(deadline, clock.now + .milliseconds(20)))
        }
    }

    /// The last step before the app ends: a text still downloading is handled as the file it is.
    public func endPendingDownloads() {
        for (id, download) in textDownloads.sorted(by: { $0.value.message.receivedAt < $1.value.message.receivedAt }) {
            download.task.cancel()
            completeTextDownload(id, text: nil)
        }
        saveState()
    }

    /// Registers work before its task gets a chance to start.
    public func performPending(_ work: @escaping @MainActor () async -> Void) {
        pendingWork += 1
        Task {
            defer { pendingWork -= 1 }
            await work()
        }
    }

    /// Network change or wake: every stream reconnects now instead of waiting for its watchdog.
    /// Calls within 1 s collapse into one more reconnect at the end of that second, so the last change still wins.
    /// `stop()` cancels a pending one.
    public func reconnectAll() {
        let elapsed = now().timeIntervalSince(lastReconnectAll)
        guard elapsed > 1 else {
            guard trailingReconnect == nil else { return }
            trailingReconnect = Task { [weak self] in
                try? await Task.sleep(for: .seconds(min(1, 1 - elapsed)))  // clock stepped back: wait at most 1 s
                guard !Task.isCancelled else { return }
                self?.reconnectStreams()
            }
            return
        }
        reconnectStreams()
    }

    private func reconnectStreams() {
        trailingReconnect?.cancel()
        trailingReconnect = nil
        lastReconnectAll = now()
        streams.values.forEach { $0.reconnectNow() }
    }

    public func startNetworkMonitoring() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor in self?.pathChanged(satisfied: satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "com.padina.ntfybar.path"))
        pathMonitor = monitor
    }

    func pathChanged(satisfied: Bool) {
        guard seenFirstPath else { seenFirstPath = true; return }  // the first update just reports the current path
        if satisfied { reconnectAll() }
    }

    // MARK: config

    public func update(_ change: (inout Config) throws -> Void) throws {
        try reloadIfChangedOnDisk(beforeSaving: store.configURL)
        let previous = lastConfigData
        var c = config
        try change(&c)
        lastConfigData = try store.saveSnapshot(c, to: store.configURL, replacing: previous)
        let old = config
        config = c
        madeUpIds = []
        rememberLogins(replacing: old)
        applyStreams()
    }

    /// One synchronous transaction. Command reads never use the repairing Settings loader.
    @discardableResult
    public func commandChange(_ run: (Config, [Rule], Data?) throws -> Outcome) throws -> Outcome {
        let configBytes = try store.commandBytes(at: store.configURL)
        let rulesBytes = try store.commandBytes(at: store.rulesURL)
        if configBytes == nil, lastConfigData != nil { throw CLIProblem("failed", "config.json can't be read.") }
        if rulesBytes == nil, lastRulesData != nil { throw CLIProblem("failed", "rules.json can't be read.") }
        var snapshot = try Self.commandDecode(Config.self, bytes: configBytes, file: "config.json") ?? Config()
        let decodedRules = try Self.commandDecode(RulesFile.self, bytes: rulesBytes, file: "rules.json") ?? RulesFile()
        let ruleSnapshot = rulesBytes == lastRulesData ? rules : decodedRules
        if configBytes == lastConfigData { snapshot = config }  // preserve generated IDs and recorded login origins
        else if let configBytes {
            guard try store.keepsRunningConfig(config, madeUpIds: madeUpIds, decoded: snapshot, data: configBytes) else {
                throw CLIProblem("failed", "config.json can't be read.")
            }
            store.applyLoginOrigins(in: configBytes, config: &snapshot, known: state.logins)
        }
        let outcome = try run(snapshot, ruleSnapshot.rules, configBytes)
        do {
            switch outcome {
            case let .saveConfig(next, _):
                guard next != snapshot else { return outcome }
                var signIns = CLIState(config: snapshot, version: "")
                if let configBytes { try signIns.inspectSignIns(configData: configBytes) }
                guard signIns.unreadableSignIns.isEmpty else {
                    throw CLIProblem("failed", "A sign-in can't be read. Check Settings › Servers.")
                }
                lastConfigData = try store.saveCommandSnapshot(next, to: store.configURL, config: configBytes, rules: rulesBytes)
                let old = config
                config = next
                madeUpIds = []
                rememberLogins(replacing: old)
                if old.plugins != next.plugins { reloadPlugins() }
                applyStreams()
            case let .saveRules(next, _):
                guard next != ruleSnapshot.rules else { return outcome }
                var updated = ruleSnapshot
                updated.rules = next
                lastRulesData = try store.saveCommandSnapshot(updated, to: store.rulesURL, config: configBytes, rules: rulesBytes)
                rules = updated
                dispatcher.rules.rules = next
            case .system:
                try store.checkCommandSnapshot(config: configBytes, rules: rulesBytes)
            case .answer, .work: break
            }
        } catch let problem as CLIProblem {
            throw problem
        } catch {
            throw CLIProblem("failed", "Couldn't save NtfyBar's settings.")
        }
        return outcome
    }

    private static func commandDecode<T: Decodable>(_ type: T.Type, bytes: Data?, file: String) throws -> T? {
        guard let bytes else { return nil }
        do { return try ConfigStore.decoder.decode(type, from: bytes) }
        catch { throw CLIProblem("failed", "\(file) can't be read.") }
    }

    private static func madeUpIds(_ config: Config, in data: Data) -> Set<UUID> {
        let text = String(decoding: data, as: UTF8.self).uppercased()
        return Set((config.servers.map(\.id) + config.topics.map(\.id)).filter { !text.contains($0.uuidString) })
    }

    /// A file read from disk never makes an address forgotten; a login removed in the app (`old`: the config before) does.
    private func rememberLogins(replacing old: Config? = nil) {
        let present = Dictionary(config.servers.compactMap { s in s.savedLogin.map { (s.id.uuidString, $0) } }, uniquingKeysWith: { a, _ in a })
        var logins = state.logins.merging(present) { _, new in new }
        for s in old?.servers ?? [] where s.auth != .none && (config.server(s.id)?.auth ?? ServerAuth.none) == .none { logins[s.id.uuidString] = nil }
        guard logins != state.logins else { return }
        state.logins = logins
        saveState()
    }

    /// Checks config.json and rules.json every `interval` seconds and applies edits made outside the
    /// app (a text editor, a script, an agent) without a restart.
    public func startWatchingFiles(interval: Double = 2) {
        watchTask?.cancel()
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                self?.reloadIfChangedOnDisk()
            }
        }
    }

    /// Applies a changed config.json / rules.json. A file that doesn't parse (half-written, a typo)
    /// is ignored and the running settings stay — it is never replaced by defaults or moved aside.
    public func reloadIfChangedOnDisk() {
        try? reloadIfChangedOnDisk(beforeSaving: nil)
    }

    private func reloadIfChangedOnDisk(beforeSaving: URL?, force: Bool = false) throws {
        var changed = force
        defer {
            if changed {
                reloadPlugins()
                applyStreams()
            }
        }
        if let (data, c) = try readFile(Config.self, at: store.configURL, lastData: lastConfigData, beforeSaving: beforeSaving, force: force,
                                       validate: { try store.keepsRunningConfig(config, madeUpIds: madeUpIds, decoded: $0, data: $1) }) {
            lastConfigData = data
            if let data, var c {
                lastConfigData = (try? store.recordLoginOrigins(in: data, config: &c, known: state.logins)) ?? data
                config = c
                madeUpIds = Self.madeUpIds(c, in: data)
                rememberLogins()
                changed = true
                Log.config.info("config.json changed on disk; applied")
            }
        }
        if let (data, r) = try readFile(RulesFile.self, at: store.rulesURL, lastData: lastRulesData, beforeSaving: beforeSaving, force: force) {
            lastRulesData = data
            if let r {
                rules = r
                dispatcher.rules.rules = r.rules
                changed = true
                Log.config.info("rules.json changed on disk; applied")
            }
        }
    }

    private func readFile<T: Decodable>(_ type: T.Type, at url: URL, lastData: Data?, beforeSaving: URL?, force: Bool,
                                        validate: (T, Data) throws -> Bool = { _, _ in true }) throws -> (Data?, T?)? {
        let saving = beforeSaving == url
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if saving, (error as NSError).code != NSFileReadNoSuchFileError {
                try store.copyCorruptFile(at: url, data: nil)
            }
            return saving ? (nil, nil) : nil
        }
        let changed = force || data != lastData
        guard changed || saving else { return nil }
        do {
            let value = try ConfigStore.decoder.decode(type, from: data)
            guard try validate(value, data) else { throw CocoaError(.fileReadCorruptFile) }
            return (data, changed ? value : nil)
        } catch {
            if saving { try store.copyCorruptFile(at: url, data: data) }
            if changed { Log.config.error("unreadable \(url.lastPathComponent, privacy: .public); keeping the running settings") }
            return (data, nil)
        }
    }

    public func updateRules(_ change: (inout [Rule]) throws -> Void) throws {
        try reloadIfChangedOnDisk(beforeSaving: store.rulesURL)
        let previous = lastRulesData
        var r = rules
        try change(&r.rules)
        lastRulesData = try store.saveSnapshot(r, to: store.rulesURL, replacing: previous)
        rules = r
        dispatcher.rules.rules = r.rules
    }

    /// After "Edit config file…" / "Edit rules file…": re-read both files from disk.
    public func reloadFromDisk() {
        try? reloadIfChangedOnDisk(beforeSaving: nil, force: true)
    }

    /// Its history and its place in rules go only once the topic itself is gone from the file.
    public func removeTopic(_ id: UUID) throws {
        try update { $0.topics.removeAll { $0.id == id } }
        clearHistory(topicId: id)
        try updateRules { RulesFile.detachTopic(id, from: &$0) }
    }

    // MARK: plugins

    public func removePluginFolder(_ path: String) throws {
        let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        try update { c in
            c.plugins.localFolders.removeAll { $0 == path }
            c.plugins.grants = c.plugins.grants.filter { _, grant in
                guard grant.source.hasPrefix("local:") else { return true }
                let source = URL(fileURLWithPath: String(grant.source.dropFirst("local:".count))).standardizedFileURL.path
                return source != root && !source.hasPrefix(prefix)
            }
        }
        reloadPlugins()
    }

    public func reloadPlugins() {
        plugins.reload(config: config)
        pluginPackages = plugins.packages
    }

    public func pluginName(_ id: String) -> String { plugins.package(id)?.manifest.map { localizedPlugin($0.name) } ?? id }

    /// The user agreed to everything the manifest declares, for this exact source.
    public func consent(to package: PluginManager.Package) throws {
        guard let m = package.manifest, pluginPackages.contains(where: {
            $0.manifest == m && $0.source == package.source && $0.folder == package.folder && $0.state != .invalid
        }) else { return }
        let previous = try archivePluginStorage(m.id, source: package.source)
        do {
            try update { c in
                c.plugins.grants[m.id] = PluginGrant(permissions: m.permissions, consented: m.permissions, source: package.source.key)
                c.plugins.disabledIds.removeAll { $0 == m.id }
            }
        } catch {
            restorePluginStorage(m.id, from: previous)
            throw error
        }
        reloadPlugins()
    }

    /// Per-permission switch; revoking rebuilds the plugin's context without that method.
    public func setPermission(_ permission: Permission, pluginId: String, granted: Bool) throws {
        try update { c in
            guard var g = c.plugins.grants[pluginId] else { return }
            g.permissions.removeAll { $0 == permission.rawValue }
            if granted, g.consented.contains(permission.rawValue) { g.permissions.append(permission.rawValue) }
            c.plugins.grants[pluginId] = g
        }
        reloadPlugins()
    }

    public func setPluginEnabled(_ id: String, _ enabled: Bool) throws {
        try update { c in
            c.plugins.disabledIds.removeAll { $0 == id }
            if !enabled { c.plugins.disabledIds.append(id) }
        }
        reloadPlugins()
    }

    /// Installed (marketplace) packages only; bundled ones are disabled instead.
    public func uninstallPlugin(_ id: String) throws {
        guard PluginManifest.isValidId(id) else { return }
        try? FileManager.default.removeItem(at: store.pluginsDirectory.appendingPathComponent(id, isDirectory: true))
        try? FileManager.default.removeItem(at: PluginStorage.file(in: pluginDataDirectory, pluginId: id))
        try? FileManager.default.removeItem(at: PluginStorage.previousFile(in: pluginDataDirectory, pluginId: id))
        try update { c in
            c.plugins.grants[id] = nil
            c.plugins.installedFrom[id] = nil
            c.plugins.disabledIds.removeAll { $0 == id }
        }
        reloadPlugins()
    }

    /// Why a marketplace entry may not be installed here, or nil. An id that is bundled, loaded from
    /// a local folder, or installed from a different marketplace can't be replaced from this one —
    /// otherwise any added marketplace could take over a trusted plugin with an "update".
    public func installConflict(id: String, marketplaceURL: String) -> String? {
        for pkg in pluginPackages where pkg.id == id && pkg.manifest != nil {
            switch pkg.source {
            case .bundled: return localized("Bundled with NtfyBar")
            case .local: return localized("Conflicts with a plugin in a local folder")
            case .installed:
                let from = config.plugins.installedFrom[id] ?? ""
                if from != marketplaceURL {
                    if let host = URL(string: from)?.host() { return localized("Conflicts with the installed copy from \(host)") }
                    return localized("Conflicts with the installed copy from another marketplace")
                }
            }
        }
        if PluginManifest.isOfficialId(id), marketplaceURL != PluginSettings.officialMarketplace {
            return localized("The com.ntfybar namespace is reserved for the official marketplace")
        }
        return nil
    }

    /// Writes a verified marketplace package and records the user's consent in one go.
    public func install(_ prepared: PreparedInstall) throws {
        if let conflict = installConflict(id: prepared.manifest.id, marketplaceURL: prepared.marketplaceURL) {
            throw MarketplaceError.invalidEntry(conflict)
        }
        let m = prepared.manifest
        if let installed = pluginPackages.first(where: { $0.id == m.id && $0.source == .installed })?.manifest,
           PluginManifest.compareVersions(m.version, installed.version) == .orderedAscending {
            throw MarketplaceError.invalidEntry(localized("A newer version is already installed"))
        }
        let previous = try archivePluginStorage(m.id, source: .installed, marketplaceURL: prepared.marketplaceURL)
        do {
            try Marketplace.commit(prepared, into: store.pluginsDirectory) {
                try update { c in
                    c.plugins.installedFrom[m.id] = prepared.marketplaceURL
                    c.plugins.grants[m.id] = PluginGrant(permissions: m.permissions, consented: m.permissions,
                                                         source: PluginManager.Source.installed.key)
                    c.plugins.disabledIds.removeAll { $0 == m.id }
                }
            }
        } catch {
            restorePluginStorage(m.id, from: previous)
            reloadPlugins()
            throw error
        }
        reloadPlugins()
    }

    private func archivePluginStorage(_ id: String, source: PluginManager.Source, marketplaceURL: String? = nil) throws -> URL? {
        let changedGrant = config.plugins.grants[id]?.source != source.key  // also when nothing says who wrote it
        let changedMarketplace = marketplaceURL.flatMap { url in config.plugins.installedFrom[id].map { $0 != url } } ?? false
        guard changedGrant || changedMarketplace else { return nil }
        return try PluginStorage.archive(in: pluginDataDirectory, pluginId: id)
    }

    private func restorePluginStorage(_ id: String, from previous: URL?) {
        guard let previous else { return }
        do {
            try FileManager.default.moveItem(at: previous, to: PluginStorage.file(in: pluginDataDirectory, pluginId: id))
        } catch {
            Log.plugins.error("could not restore plugin storage: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// A plugin popup button was pressed: call the plugin's onPopupAction with the message that
    /// triggered the popup. Unknown plugin/message → close.
    public func pluginPopupAction(_ ref: PopupContent.PluginRef, buttonId: String, topicId: UUID?, messageId: String?) -> PopupActionResult {
        guard let runtime = plugins.runtime(ref.pluginId), plugins.package(ref.pluginId)?.source.key == ref.source, let topicId, let messageId,
              let topic = config.topic(topicId), let m = history.message(topicId: topicId, id: messageId),
              isFromPresentServer(m, topic) else { return .stale }
        do {
            return try runtime.popupAction(ctx: ProviderContext(message: m, topic: topic, config: config), buttonId: buttonId, state: ref.state)
        } catch {
            Log.plugins.error("\(ref.pluginId, privacy: .public) onPopupAction: \(String(describing: error), privacy: .private)")
            return .failed
        }
    }

    /// The topic was not moved to another server or name since. Old rows don't say their server.
    private func isFromPresentServer(_ m: Message, _ topic: TopicConfig) -> Bool {
        m.ntfy.topic == topic.topic && (m.server == nil || m.server == config.server(topic.serverId)?.baseURL?.absoluteString)
    }

    // MARK: history actions

    public func markAllRead() {
        history.markRead()
        refreshCounters()
    }

    /// Which ones it marked, for `markUnread(rows:)`.
    @discardableResult
    public func markRead(matching filter: HistoryFilter, times: Range<Int64>? = nil, olderThan: Message? = nil) -> [Int64] {
        defer { refreshCounters() }
        return history.markRead(matching: filter, times: times, olderThan: olderThan)
    }

    public func markUnread(rows: [Int64]) {
        history.markUnread(rows: rows)
        refreshCounters()
    }

    public func markUnread(_ m: Message) {
        history.markUnread(m)
        refreshCounters()
    }

    @discardableResult
    public func delete(_ m: Message) -> HistoryStore.Deleted? {
        defer { refreshCounters() }
        return history.delete(m)
    }

    public func restore(_ deleted: HistoryStore.Deleted) {
        guard config.topic(deleted.message.topicId) != nil else { return }
        history.restore(deleted)
        refreshCounters()
    }

    public func restore(_ m: Message) {
        guard config.topic(m.topicId) != nil else { return }  // removed while Undo was offered
        history.restore(m)
        refreshCounters()
    }

    /// nil = on again. A date in the past needs no cleaning up: it says nothing any more.
    public func mute(_ topicId: UUID, until: Date?) {
        try? update { c in
            if let i = c.topics.firstIndex(where: { $0.id == topicId }) { c.topics[i].mutedUntil = until }
        }
    }

    public func markRead(_ m: Message) {
        history.markRead(topicId: m.topicId, id: m.ntfy.id)
        refreshCounters()
    }

    public func record(_ step: NoticeStep, topicId: UUID, id: String) {
        history.addStep(step, topicId: topicId, id: id)
        historyChanges += 1
    }

    @discardableResult
    public func clearHistory(topicId: UUID?) -> Bool {
        onHistoryCleared?()
        defer { refreshCounters() }
        let cleared: Bool
        if let topicId, config.topic(topicId) == nil {
            cleared = history.removeTopic(topicId)
        } else {
            cleared = history.clear(topicId: topicId)
        }
        do {
            if let topicId {
                try ownNotices.remove { $0.refs["topic"] == topicId.uuidString }
            } else {
                try ownNotices.clear()
            }
            return cleared
        } catch {
            return false
        }
    }

    public func applyRetention(topicId: UUID) {
        guard let topic = config.topic(topicId) else { return }
        history.purge(topicId: topicId, keep: topic.retention.count, days: topic.retention.days, now: now())
        trimOwnNotices(at: now())
        refreshCounters()
    }

    public func refreshCounters() {
        unread = history.unread()
        historyChanges += 1
        recent = history.recent(limit: 8)
    }

    // MARK: publishing

    /// Publishes to one of the user's topics. Quiet hours cap the priority; `rateKey` groups
    /// publishes for the 10-per-minute limit ("rules", a plugin id, …; nil = not limited).
    @discardableResult
    public func publish(_ req: PublishRequest, rateKey: String?) async throws -> String? {
        pendingWork += 1
        defer { pendingWork -= 1 }
        guard let topic = config.topic(req.topicId), let server = config.server(topic.serverId),
              TopicConfig.isValidTopicName(topic.topic) else { throw PublishError.unknownTopic }
        if let rateKey, !allowPublish(rateKey) { throw PublishError.rateLimited }
        return try await publish(req, topic: topic, server: server)
    }

    private func allowPublish(_ rateKey: String) -> Bool {
        guard !publishLimiter.allow(rateKey, at: now()) else { return true }
        Log.publish.error("publish rate limit hit (\(rateKey, privacy: .public))")
        return false
    }

    private func publish(_ req: PublishRequest, topic: TopicConfig, server: ServerConfig,
                         priorityOverride: Int? = nil, logFailure: Bool = true) async throws -> String? {
        // Quiet hours apply to when the message will arrive.
        let priority = priorityOverride ?? config.quietHours.cap(req.priority, at: now().addingTimeInterval(Double(req.delay ?? 0)))
        if req.delay != nil {
            // A scheduled message is meant to come back and run rules (e.g. a snooze): no loop guard.
            return try await publisher.publish(req, server: server, topic: topic.topic, priority: priority)
        }
        // Written down before it goes out: the stream may echo it before the POST returns an id, and the app may end in between.
        let own = StreamState.OwnMessage(at: now(), words: Self.words(topicId: req.topicId, title: req.title, message: req.message),
                                         // As the server gives them back: split at commas, trimmed, no empty ones.
                                         tags: req.tags.flatMap { $0.split(separator: ",") }
                                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        pruneOwn()
        state.ownMessages.append(own)
        saveState()
        /// The entry of this send. Gone when its echo came first, or when the echo of an equal send took it: then that one's entry stands in.
        func settle(_ new: StreamState.OwnMessage?) {
            guard let i = state.ownMessages.firstIndex(of: own)
                    ?? state.ownMessages.firstIndex(where: { $0.id == nil && $0.words == own.words && $0.tags == own.tags }) else { return }
            if let new { state.ownMessages[i] = new } else { state.ownMessages.remove(at: i) }
            saveState()
        }
        do {
            let id = try await publisher.publish(req, server: server, topic: topic.topic, priority: priority)
            if let id {
                let known = "\(req.topicId.uuidString)/\(id)"
                // Its echo was here already and took an entry with these words. One that is left belongs to an equal send.
                if let i = echoedByWords.firstIndex(of: known) { echoedByWords.remove(at: i) } else { settle(.init(at: own.at, id: known)) }
            }
            return id
        } catch {
            let unsure = Self.publishUncertain(error)
            if unsure {  // no answer, or a server or proxy in trouble: it may have arrived all the same
                var late = own
                late.at = now()
                settle(late)
            } else { settle(nil) }
            if logFailure { Log.publish.error("publish failed: \(String(describing: error), privacy: .public)") }
            throw error
        }
    }

    /// A user-initiated send (Send clipboard shortcut, Publish window): each item is one message, in order, to one
    /// topic. The sender tag goes first in the tags. Not rate limited; the loop guard applies.
    /// Every item is checked before the first upload. Returns how many messages went out; `onSent` gets that number after each one.
    @discardableResult
    public func send(_ items: [Outgoing], topicId: UUID, title: String?, tags: [String], priority: Int,
                     excludingDataFiles: Bool = false, onSent: @MainActor (Int) -> Void = { _ in }) async throws -> Int {
        pendingWork += 1
        defer { pendingWork -= 1 }
        let tags = ([config.publish.deviceTag] + tags).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let base = PublishRequest(topicId: topicId, title: title?.isEmpty == false ? title : nil, message: "",
                                  priority: min(5, max(1, priority)), tags: tags)
        let requests = try Outgoing.requests(items, base: base, excluding: excludingDataFiles ? store.directory : nil)
        for (i, r) in requests.enumerated() {
            do { try await publish(r, rateKey: nil) } catch let e as PublishError where i > 0 {
                throw PublishError.partial(sent: i, of: requests.count, cause: e)
            }
            onSent(i + 1)
        }
        if config.publish.lastTopicId != topicId { try? update { $0.publish.lastTopicId = topicId } }
        return requests.count
    }

    private static func publishUncertain(_ error: Error) -> Bool {
        switch error as? PublishError { case .transport?, .http(500...)?: true; default: false }
    }

    /// A command reserves its entire batch before sending. Each request uses the latest on-disk permission.
    public func sendCommand(_ batch: CLISend, expires requestedExpiry: Date? = nil) async -> WorkResult {
        pendingWork += 1
        defer { pendingWork -= 1 }
        guard let id = batch.topicID, let identity = batch.identity else { return .send(sent: 0, uncertain: false, reason: .topicChanged) }
        let files = batch.files.map { URL(fileURLWithPath: $0) }
        let items = (batch.text.map { [Outgoing.text($0)] } ?? []) + files.map(Outgoing.file)
        guard publishLimiter.allow("command line", at: now(), count: items.count) else {
            return .send(sent: 0, uncertain: false, reason: .rateLimited)
        }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(600))
        let expires = min(requestedExpiry ?? .distantFuture, now().addingTimeInterval(600))
        var sent = 0
        var initialQuiet: (active: Bool, cap: Int)?
        for item in items {
            guard !isTerminating, !Task.isCancelled, clock.now < deadline, now() < expires else {
                return .send(sent: sent, uncertain: false, reason: .failed)
            }
            var target: (Config, TopicConfig, ServerConfig)?
            do {
                try commandChange { config, _, _ in
                    if let topic = config.topic(id), topic.enabled, config.commandsMaySend(topic),
                       config.commandIdentity(for: topic) == identity, let server = config.server(topic.serverId) {
                        target = (config, topic, server)
                    }
                    return .answer(CLIAnswer())
                }
            } catch { return .send(sent: sent, uncertain: false, reason: .failed) }
            guard let (config, topic, server) = target else {
                return .send(sent: sent, uncertain: false, reason: .topicChanged)
            }
            let quiet = config.quietHours
            let at = now()
            let active = quiet.enabled && quiet.contains(at)
            let cap = quiet.cap(batch.priority, at: at)
            if let initialQuiet, active && (!initialQuiet.active || cap < initialQuiet.cap) {
                return .send(sent: sent, uncertain: false, reason: .quietHours)
            }
            initialQuiet = initialQuiet ?? (active, cap)
            var base = PublishRequest(topicId: id, title: batch.title ?? config.publish.title, message: "",
                                      priority: cap, tags: ([config.publish.deviceTag] + batch.tags)
                                        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            if base.title?.isEmpty == true { base.title = nil }
            do {
                let request = try Outgoing.requests([item], base: base, excluding: store.directory)[0]
                guard clock.now < deadline, now() < expires else { return .send(sent: sent, uncertain: false, reason: .failed) }
                _ = try await publish(request, topic: topic, server: server, priorityOverride: cap, logFailure: false)
                sent += 1
            } catch {
                let reason: WorkRefusal = switch error as? PublishError {
                case .unreadableFile?, .fileTooLarge?: .invalidFiles
                default: .failed
                }
                return .send(sent: sent, uncertain: Self.publishUncertain(error), reason: reason)
            }
        }
        _ = try? commandChange { config, _, _ in
            var next = config
            next.publish.lastTopicId = id
            return .saveConfig(next, CLIAnswer())
        }
        return .send(sent: sent, uncertain: false)
    }

    public func enqueuePublish(_ request: PublishRequest, rateKey: String) {
        let source = dispatching
        performPending { [self] in
            guard (try? await publish(request, rateKey: rateKey)) != nil, let source else { return }
            record(NoticeStep(at: now(), what: .acted, who: .rule, code: "forwarded"), topicId: source.topicId, id: source.ntfy.id)
        }
    }

    private static func words(topicId: UUID, title: String?, message: String) -> String {
        // ntfy trims the message, so a clipboard text ending in "\n" must still match its echo.
        // It trims the title too, and makes a line break of a written "\n".
        let text = [topicId.uuidString, title ?? "", message.replacingOccurrences(of: "\\n", with: "\n")]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\u{1F}")
        return Marketplace.sha256Hex(Data(text.utf8))
    }

    /// An echo comes as late as the next connection, and a server keeps messages for hours or days: a week, at most 1000.
    private func pruneOwn() {
        let cutoff = now().addingTimeInterval(-7 * 24 * 3600)
        state.ownMessages.removeAll { $0.at <= cutoff }
        if state.ownMessages.count >= 1000 { state.ownMessages.removeFirst(state.ownMessages.count - 999) }
    }

    var ownEchoCount: Int { state.ownMessages.count }

    /// The entry a message from the stream answers: by its id, or by its words, tags and time while the id is unknown.
    private func findOwnEcho(_ m: Message) -> Int? {
        pruneOwn()
        guard !state.ownMessages.isEmpty else { return nil }
        if let i = state.ownMessages.firstIndex(where: { $0.id == m.id }) { return i }
        guard history.message(topicId: m.topicId, id: m.ntfy.id) == nil else { return nil }  // a replay after a reconnect
        let words = Self.words(topicId: m.topicId, title: m.title, message: m.body)
        return state.ownMessages.firstIndex { own in
            // Our sends carry the device tag: the same words without it come from someone else.
            guard own.words == words, own.tags.isEmpty ? m.tags.isEmpty : Set(own.tags).isSubset(of: m.tags) else { return false }
            // Just sent, or by the server's clock from the time of the send. The same words an hour later are a new message.
            // "Just sent" allows for a server clock that is off, not for an old message the server still keeps.
            let late = m.date.timeIntervalSince(own.at)
            return (now().timeIntervalSince(own.at) < 120 && abs(late) < 3600) || (-120...600).contains(late)
        }
    }

    // MARK: commands

    /// Queues a user-authored command (serial per topic). `onFailure` gets a one-line reason, `onResult` the whole result.
    public func runCommand(_ settings: CommandSettings, message m: Message, label: String? = nil, output: CommandOutput? = nil,
                           onFailure: @escaping @MainActor (String) -> Void, onResult: (@MainActor (CommandResult) -> Void)? = nil) {
        guard let topic = config.topic(m.topicId) else { return }
        let saved = WaitingCommand(topicId: m.topicId, messageId: m.ntfy.id, label: label ?? topic.displayLabel,
                                   settings: settings, output: output, text: m.body)
        var job = CommandQueue.Job(topicId: m.topicId, isWanted: { [weak self] in self?.wantsCommand(saved) == true }, run: { [weak self] in
            await self?.recordRun(.runStarted, code: "command", message: m)
            return await CommandRunner.run(settings, message: m, topic: topic)
        }, onDone: { [weak self] result in
            if !result.succeeded {
                self?.recordRun(.runFailed, code: result.timedOut ? "timeout" : "command", message: m)
            }
            Log.command.info("command exit \(result.exitCode, privacy: .public)\(result.timedOut ? " (timed out)" : "", privacy: .public) stdout: \(result.stdout, privacy: .private) stderr: \(result.stderr, privacy: .private)")
            onResult?(result)
            if !result.succeeded && settings.notifyOnFailure {
                onFailure(result.timedOut ? localized("timed out after \(settings.timeoutSec) s") : localized("exit code \(result.exitCode)"))
            }
        })
        job.saved = saved
        commands.enqueue(job)
        saveHeldCommands()
    }

    public func runShortcut(name: String, message m: Message, onFailure: @escaping @MainActor (String) -> Void) {
        runShortcut(name: name, message: m, run: { await CommandRunner.runShortcut(name: name, message: m) }, onFailure: onFailure)
    }

    func runShortcut(name: String, message m: Message, run: @escaping @Sendable () async -> CommandResult,
                     onFailure: @escaping @MainActor (String) -> Void) {
        let saved = WaitingCommand(topicId: m.topicId, messageId: m.ntfy.id, label: config.topic(m.topicId)?.displayLabel ?? "", shortcut: name, text: m.body)
        var job = CommandQueue.Job(topicId: m.topicId, isWanted: { [weak self] in self?.wantsCommand(saved) == true }, run: { [weak self] in
            await self?.recordRun(.runStarted, code: "shortcut", message: m)
            return await run()
        }, onDone: { [weak self] result in
            if !result.succeeded {
                self?.recordRun(.runFailed, code: result.timedOut ? "timeout" : "shortcut", message: m)
                onFailure(localized("Shortcut \"\(name)\" failed (exit \(result.exitCode))"))
            }
        })
        job.saved = saved
        commands.enqueue(job)
        saveHeldCommands()
    }

    private func recordRun(_ what: NoticeStep.What, code: String, message: Message) {
        record(NoticeStep(at: now(), what: what, who: .rule, code: code), topicId: message.topicId, id: message.ntfy.id)
    }

    /// A crash during a long download must not lose the commands behind it.
    private func saveHeldCommands() {
        let held = commands.held
        guard held != state.waitingCommands else { return }
        state.waitingCommands = held
        saveState()
    }

    private func wantsCommand(_ command: WaitingCommand) -> Bool {
        guard let topic = config.topic(command.topicId), topic.enabled else { return false }
        if let settings = command.settings, topic.command == settings { return true }
        return rules.rules.contains { rule in
            rule.applies(to: topic.id) && rule.actions.contains { step in
                if let settings = command.settings {
                    return step.providerId == "builtin.runCommand" && step.params.string("command") == settings.command
                }
                return step.providerId == "builtin.runShortcut" && step.params.string("name") == command.shortcut
            }
        }
    }

    private func resumeWaitingWork() {
        var missed: Set<String> = []
        func canResume(_ message: Message, topic: TopicConfig) -> Bool {
            guard topic.enabled, isFromPresentServer(message, topic) else { return false }
            if topic.processMissed || now().timeIntervalSince(message.receivedAt) <= Double(StreamURL.liveGraceSec) { return true }
            if missed.insert(message.id).inserted {
                dispatcher.recordMissed(topicId: topic.id)
            }
            return false
        }
        let pending = state.waitingCommands
        var canRun = false
        if !pending.isEmpty {
            var cleared = state
            cleared.waitingCommands = []
            do {
                try store.saveState(cleared)
                state = cleared
                canRun = true
            } catch {
                Log.config.error("could not clear saved commands: \(error.localizedDescription, privacy: .public)")
            }
        }
        // What was copied before the crash must not be replaced by an older text that arrives now.
        lastAutomaticCopy = config.topics.filter(\.copyToClipboard).compactMap { history.recent(topicId: $0.id, limit: 1).first?.receivedAt }
            .max() ?? .distantPast
        for message in history.waitingMessages() where textDownloads[message.id] == nil {
            if let topic = config.topic(message.topicId), canResume(message, topic: topic), let attachment = message.ntfy.attachment {
                downloadText(message, attachment: attachment, topic: topic)
            } else {
                history.setWaiting(message, false)
            }
        }
        if canRun {
            let effects = pending.compactMap { command -> Effect? in
                guard let message = history.message(topicId: command.topicId, id: command.messageId),
                      let topic = config.topic(command.topicId), canResume(message, topic: topic) else { return nil }
                return command.effect(for: message)
            }
            if !effects.isEmpty { onEffects?(effects) }
        }
        if dispatcher.hasPendingCatchUp { scheduleCatchUpFlush() }
    }

    // MARK: streams

    public func testConnection(_ server: ServerConfig, topics: [String]) async -> ConnectionResult {
        guard let base = server.baseURL else { return .invalidURL }
        let sameOrigin = config.server(server.id)?.origin == server.origin
        var seen: Set<String> = []
        let names = sameOrigin ? topics.filter { TopicConfig.isValidTopicName($0) && seen.insert($0).inserted } : []
        let url: URL
        if let stream = StreamURL.make(server: base, topics: names, since: Int64(now().timeIntervalSince1970)),
           var parts = URLComponents(url: stream, resolvingAgainstBaseURL: false) {
            parts.queryItems = [URLQueryItem(name: "poll", value: "1")] + (parts.queryItems ?? [])
            guard let poll = parts.url else { return .invalidURL }
            url = poll
        } else {
            url = base.appendingPathComponent("v1/account")
        }
        let timeout: TimeInterval = 10
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue(server.authorizationHeader(for: url), forHTTPHeaderField: "Authorization")
        return await withTaskGroup(of: ConnectionResult.self) { group in
            group.addTask { [session, request] in
                do {
                    let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect.shared)
                    bytes.task.cancel()
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    return switch status {
                    case 200..<300: .ok
                    case 401: .refused
                    case 403: .forbidden
                    case 300..<400: .redirected
                    default: .httpError(status)
                    }
                } catch {
                    return .unreachable
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return .unreachable
            }
            let result = await group.next() ?? .unreachable
            group.cancelAll()
            return result
        }
    }

    func streamChanged(_ state: NtfyStream.State, serverId: UUID) {
        streamStates[serverId] = state
        switch state {
        case .connected:
            warnedServers[serverId] = nil
        case .authFailed, .redirected:
            guard warnedServers[serverId] == nil, let server = config.server(serverId) else { return }
            warnedServers[serverId] = server
            let body = if case .redirected = state { localized("Server redirects — enter its final URL in Settings › Servers") }
                else { localized("The server refused the sign-in. Check Settings.") }
            onServerRefusal?(NotificationText(title: localized("NtfyBar can't receive"), body: body))
        default:
            break
        }
    }

    private func applyStreams(liveWindow: Bool = false) {
        guard !isTerminating else { return }
        warnedServers = warnedServers.filter { config.server($0.key) == $0.value }
        var wanted: [UUID: (server: ServerConfig, topics: [String: UUID])] = [:]
        for topic in config.topics where topic.enabled && TopicConfig.isValidTopicName(topic.topic) {
            guard let server = config.server(topic.serverId), server.baseURL != nil else { continue }
            wanted[server.id, default: (server, [:])].topics[topic.topic] = topic.id
        }
        for (id, stream) in streams where wanted[id] == nil {
            stream.stop()
            streams[id] = nil
            signatures[id] = nil
            streamStates[id] = nil
        }
        for (serverId, w) in wanted {
            let header = w.server.authorizationHeader()
            let signature = ([w.server.url, header ?? ""]
                + w.topics.map { "\($0.key)=\($0.value)" }.sorted()).joined(separator: "\n")
            if signatures[serverId] == signature { continue }
            streams[serverId]?.stop()
            guard let base = w.server.baseURL else { continue }
            let stream = NtfyStream(
                serverId: serverId, baseURL: base, authHeader: header, topics: w.topics,
                lastEventTime: streams[serverId]?.lastEventTime ?? state.lastEventTime[serverId.uuidString], liveWindow: liveWindow, session: session, timing: timing, now: now,
                onMessage: { [weak self] in self?.receive($0, serverId: serverId, address: base.absoluteString) },
                onState: { [weak self] in self?.streamChanged($0, serverId: serverId) })
            streams[serverId] = stream
            signatures[serverId] = signature
            stream.start()
        }
    }

    private func receive(_ r: NtfyStream.Received, serverId: UUID, address: String) {
        guard !isTerminating else { return }
        // Batch delivery and clock changes must still preserve arrival order.
        let receivedAt = max(now(), Date(timeIntervalSince1970: lastReceivedAt.timeIntervalSince1970.nextUp))
        lastReceivedAt = receivedAt
        var m = Message(topicId: r.topicId, ntfy: r.message, receivedAt: receivedAt, isCatchUp: r.isCatchUp, raw: r.raw,
                        server: address)
        let topic = config.topic(m.topicId)
        let echo = findOwnEcho(m)
        m.sent = echo != nil
        m.read = m.sent
        let clip: NtfyAttachment? = if echo == nil, let topic, AttachmentFile.isTextClip(m.ntfy.attachment),
                                       topic.copyToClipboard || topic.downloadAttachments, !m.isCatchUp || topic.processMissed {
            m.ntfy.attachment
        } else { nil }
        let result = history.insert(m, waiting: clip != nil)
        // The cursor moves only once the message is safely stored (or already was): a failed
        // insert must be replayed by the next `since=`.
        guard result != .failed else {
            Log.history.error("could not store a message; it will be fetched again on reconnect")
            streams[serverId]?.holdCursor(at: r.message.time)
            return
        }
        advanceCursor(serverId: serverId, time: r.message.time)
        if let echo {
            if state.ownMessages.remove(at: echo).id == nil { echoedByWords = echoedByWords.suffix(99) + [m.id] }
            saveStateSoon()
        }
        guard result == .inserted else { return }  // replay of a message we already have
        if let topic {
            if let clip { downloadText(m, attachment: clip, topic: topic) }
            history.purge(topicId: topic.id, keep: topic.retention.count, days: topic.retention.days, now: now())
        }
        refreshCounters()
        if echo == nil && clip == nil { dispatch(m) }
    }

    private func downloadText(_ m: Message, attachment: NtfyAttachment, topic: TopicConfig) {
        commands.reserve(for: m)
        let server = config.server(topic.serverId)
        let id = m.id
        let task = Task { [weak self, session] in
            let text = try? await AttachmentFile.downloadText(attachment, server: server, session: session)
            self?.completeTextDownload(id, text: text)
        }
        textDownloads[id] = (m, task)
    }

    private func completeTextDownload(_ id: String, text: String?) {
        guard var m = textDownloads.removeValue(forKey: id)?.message else { return }
        defer {
            commands.release(for: m)
            saveHeldCommands()  // before the released ones start
        }
        if let text {
            m.ntfy.message = text
            m.ntfy.attachment = nil
        } else {
            Log.dispatch.error("text attachment download failed; handled as a file")
        }
        history.setWaiting(m, false)  // before the dispatch: a command must not run twice
        dispatch(m)
        if let topic = config.topic(m.topicId) {
            history.purge(topicId: topic.id, keep: topic.retention.count, days: topic.retention.days, now: now())
            refreshCounters()
        }
    }

    public func claimCopy(for message: Message) -> Bool {
        guard message.receivedAt >= lastAutomaticCopy else { return false }
        lastAutomaticCopy = message.receivedAt
        return true
    }

    /// The message whose effects run right now: a send they ask for is a step of it, once it went out.
    @ObservationIgnored private var dispatching: Message?

    private func dispatch(_ m: Message) {
        let at = now()
        let decision = dispatcher.decide(m, config: config, now: at)
        if let code = decision.notShown {
            record(NoticeStep(at: at, what: .notShown, who: .app, code: code), topicId: m.topicId, id: m.ntfy.id)
        }
        let effects = decision.effects.filter {
            if case .copy = $0 { return claimCopy(for: m) }
            return true
        }
        if effects.contains(where: Dispatcher.isAlert) {  // shown as a banner or popup: the Ko-fi card's count
            state.supportPrompt.delivered += 1
            saveStateSoon()
        }
        if let onEffects, !effects.isEmpty {
            var recorded: Set<String> = []
            for effect in effects {
                let code: String
                switch effect {
                case .copy: code = "copied"
                case .openURL: code = "opened"
                default: continue
                }
                if recorded.insert(code).inserted {
                    record(NoticeStep(at: at, what: .acted, who: .rule, code: code), topicId: m.topicId, id: m.ntfy.id)
                }
            }
            dispatching = m
            onEffects(effects)
            dispatching = nil
        }
        if dispatcher.hasPendingCatchUp { scheduleCatchUpFlush() }
    }

    @ObservationIgnored private var stateSaveTask: Task<Void, Never>?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    /// What config.json / rules.json held when we last read or wrote them.
    @ObservationIgnored private var lastConfigData: Data?
    @ObservationIgnored private var lastRulesData: Data?
    /// Ids config.json doesn't have: its hand-written entries got them when they were read.
    @ObservationIgnored private var madeUpIds: Set<UUID> = []

    private func advanceCursor(serverId: UUID, time: Int64) {
        streams[serverId]?.advanceCursor(to: time)
        let key = serverId.uuidString
        // the stream's cursor, not `time`: the disk cursor must not pass a held message
        let t = streams[serverId]?.lastEventTime ?? time
        guard t > state.lastEventTime[key] ?? 0 else { return }
        state.lastEventTime[key] = t
        saveStateSoon()
    }

    /// Debounced: a 500-message replay must not mean 500 file writes.
    private func saveStateSoon() {
        guard stateSaveTask == nil else { return }
        stateSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.saveState()
        }
    }

    /// Ko-fi ask bookkeeping in state.json. The app writes it at user pace, so a write saves at once.
    public var supportPrompt: SupportPromptState {
        get { state.supportPrompt }
        set { state.supportPrompt = newValue; saveState() }
    }

    public func saveState() {
        stateSaveTask?.cancel()
        stateSaveTask = nil
        do { try store.saveState(state) } catch { Log.config.error("state.json: \(error.localizedDescription, privacy: .public)") }
    }

    private func scheduleCatchUpFlush() {
        flushTask?.cancel()
        flushTask = Task { [weak self, catchUpDebounce] in
            try? await Task.sleep(for: .seconds(catchUpDebounce))
            guard !Task.isCancelled, let self else { return }
            let effects = self.dispatcher.flushCatchUp(config: self.config, now: self.now())
            if !effects.isEmpty { self.onEffects?(effects) }
        }
    }

    private func purgeAll(interruptingBefore started: Date? = nil) {
        let at = now()
        for topic in config.topics {
            history.purge(topicId: topic.id, keep: topic.retention.count, days: topic.retention.days, now: at)
        }
        trimOwnNotices(at: at, interruptingBefore: started)
        refreshCounters()
    }

    /// Not on the main thread: the file's lock can be busy. At the start it also closes the pop-ups the last run left open;
    /// a banner stays in Notification Center and "later" has its own date, so those are not interrupted.
    private func trimOwnNotices(at: Date, interruptingBefore started: Date? = nil) {
        let notices = ownNotices, days = config.topics.map(\.retention.days).max() ?? 30
        DispatchQueue.global(qos: .utility).async {
            _ = try? notices.trim(days: days, now: at)
            guard let started else { return }
            notices.interruptOpen(where: { entry in
                guard let last = entry.outcomeStep, last.at <= started else { return false }
                return last.what != .snoozed && last.code != "banner"
            }, now: started)
        }
    }
}

extension Engine: PluginHost {
    public var pluginDataDirectory: URL { store.pluginDataDirectory }

    public func isGranted(_ pluginId: String, _ permission: Permission) -> Bool {
        guard let pkg = plugins?.package(pluginId), pkg.state == .active, let m = pkg.manifest else { return false }
        return PluginManager.effectivePermissions(m, source: pkg.source, config: config).contains(permission)
    }

    public func history(topicId: UUID, before: Int64?, after: Int64?, limit: Int) -> [Message] {
        if let before { return history.older(topicId: topicId, before: before, limit: limit) }
        if let after { return history.newer(topicId: topicId, after: after, limit: limit) }
        return history.recent(topicId: topicId, limit: limit)
    }

    public func history(topicId: UUID, before: Int64?, after: Int64?, limit: Int, trigger: Message?) -> [Message] {
        guard let topic = config.topic(topicId) else { return [] }
        return history.pluginHistory(topic: topic, server: config.server(topic.serverId)?.baseURL?.absoluteString,
                                     before: before, after: after, trigger: trigger, limit: limit)
    }

    /// Fire-and-forget; the 10-per-minute limit is per plugin, quiet hours and the loop guard apply.
    @discardableResult
    public func publish(pluginId: String, _ request: PublishRequest) -> Bool {
        guard let (topic, server) = config.publishTarget(request.topicId), allowPublish(pluginId) else { return false }
        performPending { [self] in _ = try? await publish(request, topic: topic, server: server) }
        return true
    }

    public func copy(_ text: String, during message: Message?) {
        if let message, !claimCopy(for: message) { return }
        onCopy?(text)
    }
    /// Paused = no browser windows popping up, same as the openURL rule action.
    public func open(_ url: URL) {
        guard SafeOpen.isAllowed(url), !config.isPaused(at: now()) else { return }
        onOpen?(url)
    }
}

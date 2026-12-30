import Darwin
import Foundation

/// state.json. Per-server stream bookmark: the newest message time seen, so reconnects ask for `since=<it>`.
/// Plus the Ko-fi ask's bookkeeping.
public struct StreamState: Codable, Equatable, Sendable {
    public var lastEventTime: [String: Int64] = [:]  // server id (uuidString) → unix seconds
    public var supportPrompt = SupportPromptState()
    /// Commands a quit left unstarted; the next start takes them.
    var waitingCommands: [WaitingCommand] = []

    /// What was sent and has not come back on the stream yet.
    var ownMessages: [OwnMessage] = []

    struct OwnMessage: Codable, Equatable, Sendable {
        var at: Date
        /// `Message.id`, once the server gave it.
        var id: String?
        /// Until then: a hash of topic, title and text, never the text itself.
        var words: String?
        var tags: [String] = []
    }

    /// An unreadable entry costs only itself.
    private struct Entry<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }
    /// Server id (uuidString) → the address its login belongs to. Kept outside config.json: a script that writes back only
    /// the fields it knows must not move a login to another address.
    var logins: [String: SavedLogin] = [:]

    struct SavedLogin: Codable, Equatable, Sendable {
        var origin: String
        var digest: String  // tells an unchanged login from a new one
    }

    public init() {}

    // Tolerant decode: a synthesized decoder throws on a missing key, and load() would then move
    // a 1.6 state.json aside — losing the stream cursor.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lastEventTime = try c.decodeIfPresent([String: Int64].self, forKey: .lastEventTime) ?? [:]
        supportPrompt = try c.decodeIfPresent(SupportPromptState.self, forKey: .supportPrompt) ?? SupportPromptState()
        waitingCommands = c.value(.waitingCommands, [Entry<WaitingCommand>]()).compactMap(\.value)
        ownMessages = c.value(.ownMessages, [Entry<OwnMessage>]()).compactMap(\.value)
        logins = (try? c.decodeIfPresent([String: SavedLogin].self, forKey: .logins)) ?? [:]
    }
}

extension ServerConfig {
    var savedLogin: StreamState.SavedLogin? {
        guard let loginFor, let header = auth.headerValue else { return nil }
        return .init(origin: loginFor, digest: Marketplace.sha256Hex(Data(header.utf8)))
    }
}

/// Files under one directory (mode 700), each written atomically with mode 600: topics and
/// credentials are secrets. `NTFYBAR_CONFIG_DIR` overrides the directory (tests, demo runs).
public struct ConfigStore: Sendable {
    public let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory ?? Self.defaultDirectory()
    }

    public static func defaultDirectory() -> URL {
        if let dir = ProcessInfo.processInfo.environment["NTFYBAR_CONFIG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NtfyBar", isDirectory: true)
    }

    public var configURL: URL { directory.appendingPathComponent("config.json") }
    public var rulesURL: URL { directory.appendingPathComponent("rules.json") }
    public var stateURL: URL { directory.appendingPathComponent("state.json") }
    public var historyURL: URL { directory.appendingPathComponent("history.sqlite") }
    public var pluginsDirectory: URL { directory.appendingPathComponent("Plugins", isDirectory: true) }
    public var pluginDataDirectory: URL { directory.appendingPathComponent("PluginData", isDirectory: true) }

    public func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    public func loadConfig() -> Config { load(Config.self, from: configURL) ?? Config() }
    public func saveConfig(_ config: Config) throws { try save(config, to: configURL) }

    /// "config.json" → "config.pre-1.4.json", same directory.
    public func backupURL(_ url: URL) -> URL {
        directory.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".pre-1.4.json")
    }

    /// Copies `url` to its `backupURL` (mode 600), when it exists. An existing backup is kept: it holds the 1.3 file.
    public func backup(_ url: URL) throws {
        guard let data = try? Data(contentsOf: url) else { return }
        let to = backupURL(url)
        guard !FileManager.default.fileExists(atPath: to.path) else { return }
        try data.write(to: to, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: to.path)
    }

    public func loadState() -> StreamState { load(StreamState.self, from: stateURL) ?? StreamState() }
    public func saveState(_ state: StreamState) throws { try save(state, to: stateURL) }

    /// Missing file → nil. Unparseable file → moved aside (never silently overwritten) and nil.
    public func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return load(type, from: url, data: data)
    }

    func load<T: Decodable>(_ type: T.Type, from url: URL, data: Data) -> T? {
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            if (try? Data(contentsOf: url)) == data {
                try? FileManager.default.moveItem(at: url, to: corruptURL(url))
            }
            Log.config.error("unreadable \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func corruptURL(_ url: URL) -> URL {
        let base = url.deletingPathExtension()
        let stamp = "corrupt-\(Int(Date().timeIntervalSince1970))"
        var aside = base.appendingPathExtension("\(stamp).json")
        var number = 1
        while FileManager.default.fileExists(atPath: aside.path) {
            aside = base.appendingPathExtension("\(stamp)-\(number).json")
            number += 1
        }
        return aside
    }

    func copyCorruptFile(at url: URL, data: Data?) throws {
        let aside = corruptURL(url)
        if let data {
            try data.write(to: aside, options: .withoutOverwriting)
        } else {
            try FileManager.default.copyItem(at: url, to: aside)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: aside.path)
    }

    /// False for a config.json caught half-edited: it would silently drop servers or topics that work now.
    func keepsRunningConfig(_ running: Config, madeUpIds: Set<UUID>, decoded: Config, data: Data) throws -> Bool {
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let servers = raw?["servers"] as? [[String: Any]]
        let topics = raw?["topics"] as? [[String: Any]]
        func uuid(_ value: Any?) -> UUID? { (value as? String).flatMap(UUID.init(uuidString:)) }
        func retainsIDs(_ entries: [[String: Any]]?, _ runningIDs: [UUID]) -> Bool {
            guard !runningIDs.isEmpty else { return true }
            guard let entries else { return false }
            let ids = entries.compactMap { uuid($0["id"]) }
            return ids.count == entries.count || Set(runningIDs).subtracting(madeUpIds).isSubset(of: Set(ids))
        }
        guard retainsIDs(servers, running.servers.map(\.id)), retainsIDs(topics, running.topics.map(\.id)) else { return false }
        for server in running.servers where server.baseURL != nil {
            if let edited = decoded.server(server.id), edited.baseURL == nil { return false }
        }
        for (rawTopic, edited) in zip(topics ?? [], decoded.topics) {
            guard let old = running.topic(edited.id) else { continue }
            if uuid(rawTopic["serverId"]) == nil, running.server(old.serverId) != nil { return false }
            if TopicConfig.isValidTopicName(old.topic), !TopicConfig.isValidTopicName(edited.topic) { return false }
        }
        return true
    }

    /// Apply recorded origins without repairing or rewriting a command snapshot.
    func applyLoginOrigins(in data: Data, config: inout Config, known: [String: StreamState.SavedLogin]) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = object["servers"] as? [[String: Any]] else { return }
        for i in config.servers.indices where servers.indices.contains(i) && servers[i]["loginFor"] == nil {
            let server = config.servers[i]
            guard let login = known[server.id.uuidString], login.digest == server.savedLogin?.digest else { continue }
            config.servers[i].loginFor = login.origin
        }
    }

    /// Fills in a missing `loginFor`: the address on record while the login is the same, else the present one.
    func recordLoginOrigins(in data: Data, config: inout Config, known: [String: StreamState.SavedLogin]) throws -> Data {
        guard config.servers.contains(where: { $0.auth != .none }),
              var object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var servers = object["servers"] as? [[String: Any]] else { return data }
        let legacy = servers.indices.filter { servers[$0]["loginFor"] == nil && config.servers[$0].auth != .none }
        guard !legacy.isEmpty else { return data }
        for i in legacy {
            if let k = known[config.servers[i].id.uuidString], k.digest == config.servers[i].savedLogin?.digest { config.servers[i].loginFor = k.origin }
        }
        for i in legacy { servers[i]["loginFor"] = config.servers[i].loginFor.map { $0 as Any } ?? NSNull() }
        object["servers"] = servers
        let updated = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        guard try Data(contentsOf: configURL) == data else { return data }
        try write(updated, to: configURL)
        return updated
    }

    public func save<T: Encodable>(_ value: T, to url: URL) throws {
        try write(Self.encoder.encode(value), to: url)
    }

    func saveSnapshot<T: Encodable>(_ value: T, to url: URL, replacing previous: Data?) throws -> Data {
        let data = try Self.encoder.encode(value)
        guard (try? Data(contentsOf: url)) == previous else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: url])
        }
        try write(data, to: url)
        return data
    }

    func commandBytes(at url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // A dangling link is an unreadable file, not permission to create its target.
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil { return nil }
            throw CLIProblem("failed", "\(url.lastPathComponent) can't be read.")
        }
        catch { throw CLIProblem("failed", "\(url.lastPathComponent) can't be read.") }
    }

    func checkCommandSnapshot(config: Data?, rules: Data?) throws {
        guard (try? commandBytes(at: configURL) == config) == true,
              (try? commandBytes(at: rulesURL) == rules) == true else {
            throw CLIProblem("busy", "NtfyBar's settings changed. Try again.")
        }
    }

    func saveCommandSnapshot<T: Encodable>(_ value: T, to url: URL, config: Data?, rules: Data?) throws -> Data {
        let data = try Self.encoder.encode(value)
        let target = url.resolvingSymlinksInPath()
        let staging = target.deletingLastPathComponent().appendingPathComponent(".command-" + UUID().uuidString)
        let fd = open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { unlink(staging.path) }
        let written = data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return true }
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, start + offset, bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard close(fd) == 0, written else { throw CocoaError(.fileWriteUnknown) }
        try checkCommandSnapshot(config: config, rules: rules)
        guard rename(staging.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    private func write(_ data: Data, to url: URL) throws {
        try ensureDirectory()
        let target = url.resolvingSymlinksInPath()  // an atomic write would replace a link by a file
        try data.write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

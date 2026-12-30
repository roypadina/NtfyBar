import Foundation

public struct CommandLineSettings: Codable, Equatable, Sendable {
    public var allowProtected: Bool

    public init(allowProtected: Bool = false) {
        self.allowProtected = allowProtected
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        allowProtected = container.value(.allowProtected, false)
    }
}

extension Config {
    public func commandIdentity(for topic: TopicConfig) -> String? {
        guard TopicConfig.isValidTopicName(topic.topic),
              let address = server(topic.serverId)?.baseURL?.absoluteString else { return nil }
        return Marketplace.sha256Hex(Data("\(address)\n\(topic.topic)".utf8))
    }

    public func commandsMayRead(_ topic: TopicConfig) -> Bool {
        topic.commandsReadFor.map { $0 == commandIdentity(for: topic) } ?? false
    }

    public func commandsMaySend(_ topic: TopicConfig) -> Bool {
        topic.commandsSendFor.map { $0 == commandIdentity(for: topic) } ?? false
    }
}

public struct CLIAnswer: Codable, Equatable, Sendable {
    public var v = 1
    public var out: String
    public var err: String
    public var exit: Int32

    public init(out: String = "", err: String = "", exit: Int32 = 0) {
        self.out = out
        self.err = err
        self.exit = exit
    }
}

public struct CLIState: Sendable {
    public var config: Config
    public var rules: [Rule]
    public var live: Live?
    public var savedAt: Date?
    public var version: String
    public var directory: URL?
    /// The stored sign-in could not be decoded or would be lost in a config write.
    public var unreadableSignIns: Set<UUID>
    private var unreadableSignInWords: [String] = []

    public init(config: Config, rules: [Rule] = [], live: Live? = nil, savedAt: Date? = nil,
                version: String, directory: URL? = nil, unreadableSignIns: Set<UUID> = []) {
        self.config = config
        self.rules = rules
        self.live = live
        self.savedAt = savedAt
        self.version = version
        self.directory = directory
        self.unreadableSignIns = unreadableSignIns
    }

    public struct TopicFacts: Sendable {
        public var unread: Int
        public var total: Int
        public var lastAt: Date?

        public init(unread: Int = 0, total: Int = 0, lastAt: Date? = nil) {
            self.unread = unread
            self.total = total
            self.lastAt = lastAt
        }
    }

    public struct Step: Sendable {
        public var descriptor: ProviderDescriptor
        public var available: Bool
        public var required: Set<String>

        public init(_ descriptor: ProviderDescriptor, available: Bool = true, required: Set<String> = []) {
            self.descriptor = descriptor
            self.available = available
            self.required = required
        }
    }

    public struct Live: Sendable {
        public var streams: [UUID: NtfyStream.State]
        public var topics: [UUID: TopicFacts]
        public var plugins: [PluginManager.Package]
        public var steps: [Step]
        public var system: [String: JSONValue]
        public var sounds: [String]
        public var dirtyTopics: Set<UUID>
        public var dirtyServers: Set<UUID>
        public var dirtyRules: Set<UUID>

        public init(streams: [UUID: NtfyStream.State] = [:], topics: [UUID: TopicFacts] = [:],
                    plugins: [PluginManager.Package] = [], steps: [Step] = [], system: [String: JSONValue] = [:],
                    sounds: [String] = [], dirtyTopics: Set<UUID> = [], dirtyServers: Set<UUID> = [],
                    dirtyRules: Set<UUID> = []) {
            self.streams = streams
            self.topics = topics
            self.plugins = plugins
            self.steps = steps
            self.system = system
            self.sounds = sounds
            self.dirtyTopics = dirtyTopics
            self.dirtyServers = dirtyServers
            self.dirtyRules = dirtyRules
        }
    }

    public static func saved(directory: URL, version: String = "") throws -> CLIState {
        let store = ConfigStore(directory: directory)
        var config = Config()
        var savedAt: Date?
        let configData = try savedBytes(store.configURL)
        if let data = configData {
            do {
                config = try ConfigStore.decoder.decode(Config.self, from: data)
                let raw = try JSONDecoder().decode(JSONValue.self, from: data)
                if raw["servers"]?.array == nil { config.servers = [] }
                savedAt = try store.configURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            } catch {
                throw CLIProblem("failed", "config.json can't be read.")
            }
        } else {
            config.servers = []
        }
        let rules: [Rule]
        if let data = try savedBytes(store.rulesURL) {
            do { rules = try ConfigStore.decoder.decode(RulesFile.self, from: data).rules }
            catch { throw CLIProblem("failed", "rules.json can't be read.") }
        } else {
            rules = []
        }
        var state = CLIState(config: config, rules: rules, savedAt: savedAt, version: version, directory: directory)
        if let configData { try state.inspectSignIns(configData: configData) }
        return state
    }

    /// Supply the same bytes used to decode config, ahead of a live transaction.
    public mutating func inspectSignIns(configData: Data) throws {
        guard let raw = try? JSONDecoder().decode(JSONValue.self, from: configData), raw.object != nil else {
            throw CLIProblem("failed", "config.json can't be read.")
        }
        guard let servers = raw["servers"]?.array else { return }
        let unreadable = zip(servers, config.servers).filter { !Self.validSignIn($0.0["auth"]) }
        unreadableSignIns.formUnion(unreadable.map { $0.1.id })
        unreadableSignInWords += unreadable.flatMap { server, _ in
            ["pass", "token"].compactMap { server["auth"]?[$0]?.rawString }
        }
    }

    func redactor(config after: Config? = nil) -> CLIRedactor {
        CLIRedactor([config] + (after.map { [$0] } ?? []), extra: unreadableSignInWords)
    }

    private static func validSignIn(_ auth: JSONValue?) -> Bool {
        switch auth?["type"] {
        case .string("none"): return true
        case .string("token"): if case .string = auth?["token"] { return true }
        case .string("basic"):
            if case .string = auth?["user"], case .string = auth?["pass"] { return true }
        default: return auth == nil || auth == .null
        }
        return false
    }

    private static func savedBytes(_ url: URL) throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            throw CLIProblem("failed", "\(url.lastPathComponent) can't be read.")
        }
    }
}

public struct CLIContext: Sendable {
    public var now: Date
    public var timeZone: TimeZone
    public var newID: @Sendable () -> UUID
    public var randomTopicName: @Sendable () -> String
    public var folderExists: @Sendable (String) -> Bool
    public var computerName: String
    public var defaultDeviceTag: String

    public init(now: Date, timeZone: TimeZone, newID: @escaping @Sendable () -> UUID,
                randomTopicName: @escaping @Sendable () -> String, folderExists: @escaping @Sendable (String) -> Bool,
                computerName: String = "Mac", defaultDeviceTag: String = "ntfybar-mac") {
        self.now = now
        self.timeZone = timeZone
        self.newID = newID
        self.randomTopicName = randomTopicName
        self.folderExists = folderExists
        self.computerName = computerName
        self.defaultDeviceTag = defaultDeviceTag
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }
}

public enum Outcome: Sendable {
    case answer(CLIAnswer)
    case saveConfig(Config, CLIAnswer)
    case saveRules([Rule], CLIAnswer)
    case system(key: String, value: JSONValue, CLIAnswer)
    case work(Work)
}

public enum Work: Equatable, Sendable {
    case test(ServerConfig)
    case send(CLISend)
    case compose(CLISend)
    case messages(CLIMessageQuery)
}

public struct CLISend: Equatable, Sendable {
    public let topicID: UUID?
    /// The app rechecks identity, permission and quiet hours before each send.
    public let identity: String?
    public let text: String?
    public let title: String?
    public let priority: Int
    public let tags: [String]
    public let files: [String]
    public let legacy: Bool

    public var count: Int { files.count + (text == nil ? 0 : 1) }
}

public struct CLIMessageQuery: Equatable, Sendable {
    public let topicIDs: [UUID]
    public let since: Date?
    public let unreadOnly: Bool
    public let limit: Int
}

public enum WorkResult: Sendable {
    case test(ConnectionResult)
    case send(sent: Int, uncertain: Bool, reason: WorkRefusal? = nil)
    case compose(opened: Bool)
    /// The host filters and orders by the query and may return one extra matching item.
    case messages([Message], more: Bool)
    /// Use a core-owned message for each host condition. Server and plugin text is never an error.
    case refused(WorkRefusal)
}

public enum WorkRefusal: String, Codable, Sendable {
    case busy, failed, invalidFiles, rateLimited, topicChanged, quietHours, publishBusy
}

public struct CLIProblem: Error, Sendable {
    public let code: String
    public let message: String
    public let exit: Int32

    public init(_ code: String, _ message: String, exit: Int32 = 1) {
        self.code = code
        self.message = message
        self.exit = exit
    }
}

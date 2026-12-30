import Foundation

// Fields decode tolerantly unless falling back would discard settings or broaden their scope.
extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }
}

public enum ServerAuth: Codable, Equatable, Sendable {
    case none
    case basic(user: String, pass: String)
    case token(String)

    private enum CodingKeys: String, CodingKey { case type, user, pass, token }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch c.value(.type, "none") {
        case "basic": self = .basic(user: c.value(.user, ""), pass: c.value(.pass, ""))
        case "token": self = .token(c.value(.token, ""))
        default: self = .none
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try c.encode("none", forKey: .type)
        case let .basic(user, pass):
            try c.encode("basic", forKey: .type)
            try c.encode(user, forKey: .user)
            try c.encode(pass, forKey: .pass)
        case let .token(token):
            try c.encode("token", forKey: .type)
            try c.encode(token, forKey: .token)
        }
    }

    /// Value for the `Authorization` header, nil when the server needs none.
    public var headerValue: String? {
        switch self {
        case .none: return nil
        case let .basic(user, pass): return "Basic " + Data("\(user):\(pass)".utf8).base64EncodedString()
        case let .token(token): return token.isEmpty ? nil : "Bearer \(token)"
        }
    }
}

public struct ServerConfig: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var url: String
    public var auth: ServerAuth {
        didSet { loginFor = auth == .none ? nil : origin }
    }
    public internal(set) var loginFor: String?

    public init(id: UUID = UUID(), url: String, auth: ServerAuth = .none) {
        self.id = id
        self.url = url
        self.auth = auth
        loginFor = auth == .none ? nil : origin
    }

    private enum CodingKeys: String, CodingKey { case id, url, auth, loginFor }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        url = c.value(.url, "")  // no address: connect nowhere, never to a default one
        auth = c.value(.auth, .none)
        if auth != .none {
            loginFor = c.contains(.loginFor)
                ? (try? c.decode(String.self, forKey: .loginFor)).flatMap(Self.validatedURL).flatMap(Self.origin(of:))
                : (try? c.decode(String.self, forKey: .url)).flatMap(Self.validatedURL).flatMap(Self.origin(of:))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(url, forKey: .url)
        try c.encode(auth, forKey: .auth)
        if auth != .none { try c.encode(loginFor, forKey: .loginFor) }
    }

    public var origin: String? { baseURL.flatMap(Self.origin(of:)) }
    public var needsSignIn: Bool { auth != .none && (loginFor == nil || loginFor != origin) }

    public func authorizationHeader(for destination: URL? = nil) -> String? {
        guard let loginFor, loginFor == origin else { return nil }
        if let destination, Self.origin(of: destination) != loginFor { return nil }
        return auth.headerValue
    }

    static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let address = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(scheme)://\(address):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    /// Base URL without a trailing slash, or nil when invalid: http/https with a host, and no
    /// user info, query or fragment (they would leak into or break every request built on it).
    public var baseURL: URL? { Self.validatedURL(url) }

    public static func validatedURL(_ text: String) -> URL? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = comps.host, !host.isEmpty,
              comps.user == nil, comps.password == nil, comps.query == nil, comps.fragment == nil
        else { return nil }
        return comps.url
    }
}

/// Runtime settings of one popup, and the pre-1.4 per-topic shape (decoded for migration). Topics
/// store `PopupStyle` + `AlertBand`s.
public struct PopupSettings: Codable, Equatable, Sendable {
    public enum Level: String, Codable, Sendable, CaseIterable { case floating, overFullScreen }
    public enum Position: String, Codable, Sendable, CaseIterable { case topCenter, topRight }

    public var enabled = false
    public var timeoutSec = 20  // 0 = sticky
    public var stickyForUrgent = true
    public var level: Level = .floating
    public var position: Position = .topCenter
    /// Priority ("1"…"5") → system sound name. String keys: JSON objects can't have Int keys.
    public var soundByPriority: [String: String] = ["5": "Basso", "4": "Glass"]
    public var showCopy = true
    public var showOpen = true

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, timeoutSec, stickyForUrgent, level, position, soundByPriority, showCopy, showOpen
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PopupSettings()
        enabled = c.value(.enabled, d.enabled)
        timeoutSec = max(0, c.value(.timeoutSec, d.timeoutSec))
        stickyForUrgent = c.value(.stickyForUrgent, d.stickyForUrgent)
        level = c.value(.level, d.level)
        position = c.value(.position, d.position)
        soundByPriority = c.value(.soundByPriority, d.soundByPriority)
        showCopy = c.value(.showCopy, d.showCopy)
        showOpen = c.value(.showOpen, d.showOpen)
    }

    public func sound(forPriority priority: Int) -> String? { soundByPriority[String(priority)] }
}

/// One row of a topic's plan: what happens for messages of one ntfy priority.
public struct AlertBand: Codable, Equatable, Sendable {
    public enum Show: String, Codable, Sendable, CaseIterable { case nothing, notification, popup, both }

    public var show: Show = .notification
    /// Popup only. 0 = stays until dismissed.
    public var timeoutSec = 20
    /// System sound name played by NtfyBar; nil = none (a macOS notification then keeps its own sound).
    public var sound: String? = nil

    public init(show: Show = .notification, timeoutSec: Int = 20, sound: String? = nil) {
        self.show = show
        self.timeoutSec = timeoutSec
        self.sound = sound
    }

    private enum CodingKeys: String, CodingKey { case show, timeoutSec, sound }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        show = c.value(.show, .notification)
        timeoutSec = max(0, c.value(.timeoutSec, 20))
        let s: String? = c.value(.sound, nil)
        sound = s?.isEmpty == true ? nil : s
    }

    public var showsNotification: Bool { show == .notification || show == .both }
    public var showsPopup: Bool { show == .popup || show == .both }
    /// What the runtime reads for this `show`: the timeout only with a popup. Sound always plays.
    public var effective: AlertBand { AlertBand(show: show, timeoutSec: showsPopup ? timeoutSec : 0, sound: sound) }

    /// The 1.3 topic toggles as five bands — exactly what the 1.3 Dispatcher did per priority.
    public static func expand(notify: Bool, popup: PopupSettings, soundOverride: String?) -> [String: AlertBand] {
        var out: [String: AlertBand] = [:]
        for p in 1...5 {
            let show: Show = switch (notify, popup.enabled) {
            case (true, true): .both
            case (true, false): .notification
            case (false, true): .popup
            default: .nothing
            }
            let timeout = (p == 5 && popup.stickyForUrgent) ? 0 : popup.timeoutSec
            let sound = soundOverride ?? (popup.enabled ? popup.sound(forPriority: p) : nil)
            out[String(p)] = AlertBand(show: show, timeoutSec: timeout, sound: sound?.isEmpty == true ? nil : sound)
        }
        return out
    }
}

/// A plugin popup used in place of NtfyBar's own (e.g. Alert Card): an action provider plus its parameters.
public struct PluginCard: Codable, Equatable, Sendable {
    public var providerId: String
    public var params: Params

    public init(providerId: String, params: Params = [:]) {
        self.providerId = providerId
        self.params = params
    }

    private enum CodingKeys: String, CodingKey { case providerId, params }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providerId = c.value(.providerId, "")
        params = c.value(.params, [:])
    }
}

/// How a topic's popup looks. Timing and sound are per priority (AlertBand).
public struct PopupStyle: Codable, Equatable, Sendable {
    public var level: PopupSettings.Level = .floating
    public var position: PopupSettings.Position = .topCenter
    public var showCopy = true
    public var showOpen = true
    public var card: PluginCard? = nil

    public init() {}

    private enum CodingKeys: String, CodingKey { case level, position, showCopy, showOpen, card }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PopupStyle()
        level = c.value(.level, d.level)
        position = c.value(.position, d.position)
        showCopy = c.value(.showCopy, d.showCopy)
        showOpen = c.value(.showOpen, d.showOpen)
        card = c.value(.card, nil)
    }

    /// The runtime settings for one popup: this style plus a band's timeout. `stickyForUrgent` is
    /// false because the band already decided (timeoutSec 0 = stays).
    public func settings(timeoutSec: Int) -> PopupSettings {
        var s = PopupSettings()
        s.enabled = true; s.timeoutSec = timeoutSec; s.stickyForUrgent = false
        s.level = level; s.position = position; s.showCopy = showCopy; s.showOpen = showOpen
        s.soundByPriority = [:]
        return s
    }
}

public struct CommandSettings: Codable, Equatable, Sendable {
    public var command: String
    public var timeoutSec = 30
    public var notifyOnFailure = true

    public init(command: String, timeoutSec: Int = 30, notifyOnFailure: Bool = true) {
        self.command = command
        self.timeoutSec = timeoutSec
        self.notifyOnFailure = notifyOnFailure
    }

    private enum CodingKeys: String, CodingKey { case command, timeoutSec, notifyOnFailure }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        command = c.value(.command, "")
        timeoutSec = max(1, c.value(.timeoutSec, 30))
        notifyOnFailure = c.value(.notifyOnFailure, true)
    }
}

public struct Retention: Codable, Equatable, Sendable {
    public var count = 500
    public var days = 30

    public init(count: Int = 500, days: Int = 30) {
        self.count = count
        self.days = days
    }

    private enum CodingKeys: String, CodingKey { case count, days }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        count = max(1, c.value(.count, 500))
        days = max(1, c.value(.days, 30))
    }
}

public struct TopicConfig: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var serverId: UUID
    /// The raw topic name — a capability. Only the topic editor and config.json ever show it.
    public var topic: String
    public var label: String
    public var enabled = true
    /// Keys "1"…"5" (ntfy priority). Missing key → AlertBand() (notification, 20 s, no sound).
    public var alerts: [String: AlertBand] = TopicConfig.defaultAlerts
    public var popup = PopupStyle()
    public var copyToClipboard = false
    public var downloadAttachments = false
    public var copyAttachment = false
    public var command: CommandSettings? = nil
    public var retention = Retention()
    public var processMissed = false
    /// Global shortcuts in Hotkey text form ("ctrl+opt+shift+cmd+s"). Kept as text, so a hand-edited
    /// value NtfyBar can't use survives a save and shows as a problem in the editor.
    public var copyLatestHotkey: String? = nil
    public var runLatestHotkey: String? = nil
    public var sendClipboardHotkey: String? = nil
    /// Run with /bin/zsh on the newest message (stdin + NTFY_* env, like `command`); its output is copied.
    public var runLatestCommand: String? = nil
    /// No alerts and sounds until then (.distantFuture = until turned back on). Like `Config.pausedUntil`, for one topic, but its commands and rules go on.
    public var mutedUntil: Date? = nil
    /// Listed in the bell's panel and counted on the bell. History and popups don't look at it.
    public var inPanel = true
    public var commandsReadFor: String?
    public var commandsSendFor: String?

    public func isMuted(at now: Date) -> Bool { mutedUntil.map { $0 > now } ?? false }

    public static let priorities = [5, 4, 3, 2, 1]  // display order
    public static let defaultAlerts: [String: AlertBand] = Dictionary(uniqueKeysWithValues: priorities.map { (String($0), AlertBand()) })

    public init(id: UUID = UUID(), serverId: UUID, topic: String, label: String) {
        self.id = id
        self.serverId = serverId
        self.topic = topic
        self.label = label
    }

    private enum CodingKeys: String, CodingKey {
        case id, serverId, topic, label, enabled, alerts, popup, copyToClipboard, downloadAttachments, copyAttachment, command, retention, processMissed
        case copyLatestHotkey, runLatestHotkey, sendClipboardHotkey, runLatestCommand, mutedUntil, inPanel, commandsReadFor, commandsSendFor
    }
    /// Pre-1.4 keys: read to expand into `alerts`, never written.
    private enum LegacyKeys: String, CodingKey { case notify, popup, soundOverride }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        serverId = c.value(.serverId, UUID())
        topic = c.value(.topic, "")
        label = c.value(.label, "")
        enabled = c.value(.enabled, true)
        popup = c.value(.popup, PopupStyle())
        copyToClipboard = c.value(.copyToClipboard, false)
        downloadAttachments = c.value(.downloadAttachments, false)
        copyAttachment = c.value(.copyAttachment, false)
        command = c.value(.command, nil)
        retention = c.value(.retention, Retention())
        processMissed = c.value(.processMissed, false)
        copyLatestHotkey = c.value(.copyLatestHotkey, nil)
        runLatestHotkey = c.value(.runLatestHotkey, nil)
        sendClipboardHotkey = c.value(.sendClipboardHotkey, nil)
        runLatestCommand = c.value(.runLatestCommand, nil)
        mutedUntil = c.value(.mutedUntil, nil)
        inPanel = c.value(.inPanel, true)
        commandsReadFor = c.value(.commandsReadFor, nil)
        commandsSendFor = c.value(.commandsSendFor, nil)
        if c.contains(.alerts) {
            let read: [String: AlertBand] = c.value(.alerts, [:])
            // Only "1"…"5", every one present, so the file always round-trips with all five.
            alerts = Dictionary(uniqueKeysWithValues: Self.priorities.map { (String($0), read[String($0)] ?? AlertBand()) })
        } else {  // pre-1.4 topic, or a hand-written one
            let l = try decoder.container(keyedBy: LegacyKeys.self)
            alerts = AlertBand.expand(notify: l.value(.notify, true), popup: l.value(.popup, PopupSettings()),
                                      soundOverride: l.value(.soundOverride, nil))
        }
    }

    /// The shortcut text for an action; nil when unset or empty.
    public func hotkey(_ action: HotkeyAction) -> String? {
        let text = switch action {
        case .copyLatest: copyLatestHotkey
        case .runLatest: runLatestHotkey
        case .sendClipboard: sendClipboardHotkey
        }
        return text?.isEmpty == false ? text : nil
    }

    public func band(_ priority: Int) -> AlertBand { alerts[String(min(5, max(1, priority)))] ?? AlertBand() }
    /// A catch-up summary notification is posted when any band notifies.
    public var notifiesSomewhere: Bool { alerts.values.contains(where: \.showsNotification) }
    public var popsUpSomewhere: Bool { alerts.values.contains(where: \.showsPopup) }

    public enum PlanShape: Equatable, Sendable { case same, important(minPriority: Int), custom }
    public static let importantThresholds = [4, 5]

    /// How the five bands read: one plan, one plan plus one for priority ≥ 4 or ≥ 5, or anything else.
    public var planShape: PlanShape {
        let e = (1...5).map { band($0).effective }  // e[p - 1]
        if e.allSatisfy({ $0 == e[0] }) { return .same }
        for t in Self.importantThresholds
        where e[(t - 1)...].allSatisfy({ $0 == e[4] }) && e[..<(t - 1)].allSatisfy({ $0 == e[0] }) {
            return .important(minPriority: t)
        }
        return .custom
    }

    /// ntfy topic names: a comma would subscribe a second topic, `/` or `?` would inject into the URL path.
    public static func isValidTopicName(_ name: String) -> Bool {
        name.range(of: #"^[-_A-Za-z0-9]{1,64}$"#, options: .regularExpression) != nil
    }

    public var displayLabel: String { label.isEmpty ? "Untitled topic" : label }
    public var localizedLabel: String { label.isEmpty ? localized("Untitled topic") : label }

    /// "ntfybar-" + 22 base62 characters (~131 bits): unguessable on a public server.
    public static func randomName() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var g = SystemRandomNumberGenerator()
        return "ntfybar-" + String((0..<22).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &g)] })
    }
}

public struct PluginGrant: Codable, Equatable, Sendable {
    /// Permissions currently allowed (the user can switch single ones off).
    public var permissions: [String]
    /// Everything the user was shown and agreed to. A plugin update that declares anything beyond
    /// this needs consent again.
    public var consented: [String]
    /// Where the consented package came from: "bundled", "installed" or "local:<path>". A package
    /// with the same id from a different source gets no grants (and needs its own consent).
    public var source: String

    public init(permissions: [String], consented: [String]? = nil, source: String) {
        self.permissions = permissions
        self.consented = consented ?? permissions
        self.source = source
    }

    private enum CodingKeys: String, CodingKey { case permissions, consented, source }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        permissions = c.value(.permissions, [])
        consented = c.value(.consented, permissions)
        source = c.value(.source, "")
    }
}

public struct PluginSettings: Codable, Equatable, Sendable {
    public static let officialMarketplace = "https://raw.githubusercontent.com/roypadina/NtfyBar-Plugins/main/marketplace.json"

    public var disabledIds: [String] = []
    public var grants: [String: PluginGrant] = [:]
    public var localFolders: [String] = []
    public var marketplaces: [String] = [PluginSettings.officialMarketplace]
    /// Installed package id → the marketplace URL it came from (for the "Unverified source" badge).
    public var installedFrom: [String: String] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey { case disabledIds, grants, localFolders, marketplaces, installedFrom }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        disabledIds = c.value(.disabledIds, [])
        grants = c.value(.grants, [:])
        localFolders = c.value(.localFolders, [])
        marketplaces = c.value(.marketplaces, [PluginSettings.officialMarketplace])
        installedFrom = c.value(.installedFrom, [:])
    }
}

public struct QuietHours: Codable, Equatable, Sendable {
    public var enabled = true
    public var start = "20:00"
    public var end = "09:00"
    public var maxPriority = 4

    public init(enabled: Bool = true, start: String = "20:00", end: String = "09:00", maxPriority: Int = 4) {
        self.enabled = enabled
        self.start = start
        self.end = end
        self.maxPriority = maxPriority
    }

    private enum CodingKeys: String, CodingKey { case enabled, start, end, maxPriority }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.value(.enabled, true)
        start = c.value(.start, "20:00")
        end = c.value(.end, "09:00")
        maxPriority = min(5, max(1, c.value(.maxPriority, 4)))
    }
}

/// The Send clipboard shortcut and the Publish window. The sender tag goes first in every message's tags.
public struct PublishSettings: Codable, Equatable, Sendable {
    /// The Mac's computer name (System Settings › General › Sharing), read once.
    public static let computerName = Host.current().localizedName ?? "Mac"

    public var deviceTag = "ntfybar-mac"
    public var title = PublishSettings.computerName
    /// Topic of the last send: the Publish window preselects it.
    public var lastTopicId: UUID? = nil

    public init() {}

    private enum CodingKeys: String, CodingKey { case deviceTag, title, lastTopicId }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PublishSettings()
        deviceTag = c.value(.deviceTag, d.deviceTag)
        title = c.value(.title, d.title)
        lastTopicId = c.value(.lastTopicId, nil)
    }
}

/// Settings › General › Clicking the bell opens.
public enum BellOpens: String, Codable, Sendable, CaseIterable {
    case panel, menu

    /// What this click opens. `secondary`: a right click or Control-click.
    public func opened(secondary: Bool) -> BellOpens { secondary ? (self == .panel ? .menu : .panel) : self }
}

public struct Config: Codable, Equatable, Sendable {
    public var servers: [ServerConfig] = [ServerConfig(url: "https://ntfy.sh")]
    public var topics: [TopicConfig] = []
    public var plugins = PluginSettings()
    public var commands = CommandLineSettings()
    public var quietHours = QuietHours()
    public var launchAtLogin = true
    public var didRegisterLoginItem = false
    /// Notifications paused until this date; `Date.distantFuture` = until resumed.
    public var pausedUntil: Date? = nil
    public var publish = PublishSettings()
    public var downloadDir: String?
    public var downloadFolder: URL {
        guard let downloadDir, downloadDir.hasPrefix("/"), !downloadDir.contains("\0") else { return AttachmentFile.directory }
        return URL(fileURLWithPath: downloadDir, isDirectory: true)
    }
    /// Popup style per case; only the user's choices, a missing case uses its default.
    public var alertStyles: [PopupUrgency: AlertStyle] = [:]
    /// Rows in a group of pop-ups: open one by clicking it, or all open. Urgent rows start open either way.
    public var groupRows: GroupRows = .clickToExpand
    /// What a click on the bell opens; a right click or Control-click opens the other one.
    public var bellOpens: BellOpens = .panel
    /// 2 = topics store plans (1.4). A file without the key is 1, which triggers the one-time migration.
    public var schemaVersion = 2

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case servers, topics, plugins, commands, quietHours, launchAtLogin, didRegisterLoginItem, pausedUntil, publish, downloadDir, alertStyles, groupRows, bellOpens, schemaVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        servers = try c.decodeIfPresent([ServerConfig].self, forKey: .servers) ?? d.servers
        topics = try c.decodeIfPresent([TopicConfig].self, forKey: .topics) ?? []
        plugins = c.value(.plugins, PluginSettings())
        commands = c.value(.commands, CommandLineSettings())
        quietHours = c.value(.quietHours, QuietHours())
        launchAtLogin = c.value(.launchAtLogin, true)
        didRegisterLoginItem = c.value(.didRegisterLoginItem, false)
        pausedUntil = c.value(.pausedUntil, nil)
        publish = c.value(.publish, PublishSettings())
        downloadDir = c.value(.downloadDir, nil)
        // Per entry: an unknown case or style (e.g. "classic") drops only that entry, so it falls back to its default.
        // shortcut: a non-string value inside the object drops the whole map; per-value decode if that ever matters.
        let styles = (try? c.decodeIfPresent([String: String].self, forKey: .alertStyles)) ?? nil
        alertStyles = Dictionary(uniqueKeysWithValues: (styles ?? [:]).compactMap { key, value in
            PopupUrgency(rawValue: key).flatMap { u in AlertStyle(rawValue: value).map { (u, $0) } }
        })
        groupRows = c.value(.groupRows, .clickToExpand)
        bellOpens = c.value(.bellOpens, .panel)
        schemaVersion = c.value(.schemaVersion, 1)
    }

    public func server(_ id: UUID) -> ServerConfig? { servers.first { $0.id == id } }
    public func topic(_ id: UUID) -> TopicConfig? { topics.first { $0.id == id } }
    public func topicsCalled(_ name: String) -> [TopicConfig] {
        topics.filter { $0.enabled && ($0.topic == name || (!$0.label.isEmpty && $0.label.caseInsensitiveCompare(name) == .orderedSame)) }
    }

    func publishTarget(_ id: UUID) -> (TopicConfig, ServerConfig)? {
        guard let topic = topic(id), TopicConfig.isValidTopicName(topic.topic),
              let server = server(topic.serverId), server.baseURL != nil, !server.needsSignIn else { return nil }
        return (topic, server)
    }

    public func alertStyle(for urgency: PopupUrgency) -> AlertStyle { alertStyles[urgency] ?? urgency.defaultStyle }

    public func isPaused(at now: Date) -> Bool { pausedUntil.map { $0 > now } ?? false }
}

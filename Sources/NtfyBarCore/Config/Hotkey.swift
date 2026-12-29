import Foundation

/// A global shortcut. config.json stores it as text: modifiers, then one key, joined by "+", e.g.
/// "ctrl+opt+shift+cmd+s". Modifiers: ctrl, opt, shift, cmd (any order; at least one of ctrl, opt or
/// cmd, so a shortcut never swallows plain typing). Keys: a–z, 0–9, f1–f20, space.
public struct Hotkey: Equatable, Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)
    }

    /// macOS virtual key code: a key's position on an ANSI (US) keyboard, not the letter it types.
    public let keyCode: Int
    public let modifiers: Modifiers

    public init?(keyCode: Int, modifiers: Modifiers) {
        guard Self.names[keyCode] != nil, !modifiers.isDisjoint(with: [.control, .option, .command]) else { return nil }
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// Parses the config.json text; case and spaces around "+" don't matter. Nil when it isn't one.
    public init?(_ text: String) {
        let parts = text.lowercased().split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last, let code = Self.codes[key] else { return nil }
        var mods: Modifiers = []
        for p in parts.dropLast() {
            guard let m = Self.modifierNames[p] else { return nil }
            mods.insert(m)
        }
        self.init(keyCode: code, modifiers: mods)
    }

    /// The canonical config.json text: "ctrl+opt+shift+cmd+s".
    public var text: String { (Self.order.filter { modifiers.contains($0.0) }.map(\.1) + [Self.names[keyCode]!]).joined(separator: "+") }

    /// As macOS menus show it: "⌃⌥⇧⌘S".
    public var symbols: String {
        let name = Self.names[keyCode]!
        return Self.order.filter { modifiers.contains($0.0) }.map(\.2).joined() + (name == "space" ? localized("Space") : name.uppercased())
    }

    private static let order: [(Modifiers, String, String)] = [(.control, "ctrl", "⌃"), (.option, "opt", "⌥"), (.shift, "shift", "⇧"), (.command, "cmd", "⌘")]
    private static let modifierNames: [String: Modifiers] = ["ctrl": .control, "control": .control, "opt": .option, "option": .option,
                                                            "alt": .option, "shift": .shift, "cmd": .command, "command": .command]
    // Carbon kVK_* values (HIToolbox/Events.h); Core has no Carbon import.
    private static let codes: [String: Int] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
        "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, "space": 49,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109,
        "f11": 103, "f12": 111, "f13": 105, "f14": 107, "f15": 113, "f16": 106, "f17": 64, "f18": 79, "f19": 80, "f20": 90
    ]
    private static let names = Dictionary(uniqueKeysWithValues: codes.map { ($1, $0) })
}

/// What a topic's global shortcut does: with the topic's newest message, or send the clipboard to it.
public enum HotkeyAction: String, Sendable, CaseIterable {
    case copyLatest, runLatest, sendClipboard

    public var title: String {
        switch self {
        case .copyLatest: localized("Copy latest message")
        case .runLatest: localized("Run command on latest message")
        case .sendClipboard: localized("Send clipboard to this topic")
        }
    }

    public struct Outcome: Equatable, Sendable {
        /// Goes on the clipboard; nil = nothing copied.
        public var copy: String?
        /// Short notice for the user. Never the message body (it may hold a 2FA code).
        public var feedback: String
    }

    /// Copy latest message: the body, else the title. `latest` = the topic's newest stored message.
    public static func copyOutcome(_ latest: Message?, label: String) -> Outcome {
        guard let m = latest else { return Outcome(copy: nil, feedback: localized("No messages yet in \(label)")) }
        let title = m.title?.isEmpty == false ? m.title! : nil
        guard let text = m.body.isEmpty ? title : m.body else { return Outcome(copy: nil, feedback: localized("Nothing to copy in \(label)")) }
        return Outcome(copy: text, feedback: localized("Copied: \(title ?? label)"))
    }

    /// Run command on latest message: exit 0 with output → the output (trimmed) is copied.
    public static func commandOutcome(_ r: CommandResult) -> Outcome {
        let out = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.succeeded, !out.isEmpty {
            // The output may be a 2FA code: never show it in Notification Center.
            return Outcome(copy: out, feedback: localized("Copied (\(out.count) characters)"))
        }
        if r.timedOut { return Outcome(copy: nil, feedback: localized("The command timed out")) }
        let err = r.stderr.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return Outcome(copy: nil, feedback: err.isEmpty ? localized("No code found") : err)
    }
}

/// One topic's shortcut for one action.
public struct HotkeySlot: Hashable, Sendable {
    public var topicId: UUID
    public var action: HotkeyAction

    public init(topicId: UUID, action: HotkeyAction) {
        self.topicId = topicId
        self.action = action
    }
}

/// The shortcuts to register for a config, and why any set one can't be (shown in the topic editor).
public struct HotkeyPlan: Equatable, Sendable {
    public struct Binding: Equatable, Sendable {
        public var slot: HotkeySlot
        public var hotkey: Hotkey
    }

    public private(set) var bindings: [Binding] = []
    public private(set) var problems: [HotkeySlot: String] = [:]

    /// Enabled topics only. A combo used twice works for the first topic in the list.
    public init(config: Config) {
        for t in config.topics where t.enabled {
            for action in HotkeyAction.allCases {
                guard let text = t.hotkey(action) else { continue }
                let slot = HotkeySlot(topicId: t.id, action: action)
                guard let hotkey = Hotkey(text) else {
                    problems[slot] = localized("“\(text)” isn't a shortcut NtfyBar can use.")
                    continue
                }
                if action == .runLatest, t.runLatestCommand?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                    problems[slot] = localized("Add a command to run.")
                    continue
                }
                if let other = bindings.first(where: { $0.hotkey == hotkey }) {
                    let label = config.topic(other.slot.topicId)?.localizedLabel ?? ""
                    problems[slot] = localized("\(hotkey.symbols) is already used for \(other.slot.action.title) in \(label).")
                    continue
                }
                bindings.append(Binding(slot: slot, hotkey: hotkey))
            }
        }
    }
}

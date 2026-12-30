import Foundation

enum CLISettingType {
    case flag, number(ClosedRange<Int>), choice([String]), text(String), sound, hotkey, time, folder, tag

    var hasStructuredValue: Bool {
        switch self {
        case .flag, .number, .choice, .sound, .hotkey, .time: true
        case .text, .folder, .tag: false
        }
    }

    var label: String {
        switch self {
        case .flag: "switch"
        case .number: "number"
        case .choice, .sound: "choice"
        default: "text"
        }
    }

    func allowed(_ state: CLIState) -> JSONValue {
        switch self {
        case .flag: .array([.bool(true), .bool(false)])
        case let .number(range): .object(["min": CLIOutput.number(range.lowerBound), "max": CLIOutput.number(range.upperBound)])
        case let .choice(values): CLIOutput.strings(values)
        case let .text(description): .string(description)
        case .sound: .array([.null] + (state.live?.sounds ?? []).map(JSONValue.string))
        case .hotkey: .string("A shortcut such as ctrl+opt+s, or null.")
        case .time: .string("HH:MM in local time.")
        case .folder: .string("A folder below your home or on another volume, or null. Hidden folders, Library, Applications and the app data folder are excluded.")
        case .tag: .string("Nonempty text without spaces or commas.")
        }
    }

    func checked(_ value: JSONValue, state: CLIState, context: CLIContext) -> JSONValue? {
        let text = value.rawString
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch self {
        case .flag:
            if case .bool = value { return value }
            switch text.map(CLI.asciiLower) {
            case "on", "true": return .bool(true)
            case "off", "false": return .bool(false)
            default: return nil
            }
        case let .number(range):
            guard case let .number(n) = value, let integer = Int(exactly: n), range.contains(integer) else { return nil }
            return value
        case let .choice(choices):
            return text.map(CLI.asciiLower).flatMap { input in
                choices.first { CLI.asciiLower($0) == input }.map(JSONValue.string)
            }
        case .text:
            return trimmed.flatMap { CLIOutput.clean($0) == $0 ? .string($0) : nil }
        case .sound:
            if value == .null { return JSONValue.null }
            return text.map(CLI.asciiLower).flatMap { input in
                state.live?.sounds.first { CLI.asciiLower($0) == input }.map(JSONValue.string)
            }
        case .hotkey:
            if value == .null { return JSONValue.null }
            return text.flatMap(Hotkey.init).map { .string($0.text) }
        case .time:
            guard let text, CLI.isClockTime(text) else { return nil }
            return value
        case .folder:
            if value == .null { return JSONValue.null }
            guard let text, text.hasPrefix("/"), CLIOutput.clean(text) == text,
                  let path = context.resolveDownloadDirectory(text), CLIOutput.clean(path) == path else { return nil }
            return .string(path)
        case .tag:
            guard let text, !text.isEmpty, !text.contains(","),
                  !text.contains(where: \.isWhitespace), CLIOutput.clean(text) == text else { return nil }
            return value
        }
    }
}

struct CLIKey<Root> {
    let key: String
    let type: CLISettingType
    let help: String
    let defaultValue: (CLIContext) -> JSONValue
    let protection: String
    let needs: String?
    let covers: String
    let read: (Root) -> JSONValue
    let write: ((inout Root, JSONValue, CLIContext) -> Void)?
    let copy: (inout Root, Root) -> Void

    func describe(value: JSONValue, state: CLIState, context: CLIContext) -> JSONValue {
        .object([
            "value": value, "default": defaultValue(context), "allowed": type.allowed(state),
            "type": .string(type.label), "help": .string(help), "protected": .string(protection),
            "writable": .bool(write != nil || key.hasPrefix("system.")),
            "needs": needs.map(JSONValue.string) ?? .null
        ])
    }

    func checked(_ value: JSONValue, state: CLIState, context: CLIContext) throws -> JSONValue {
        guard let checked = type.checked(value, state: state, context: context) else {
            throw CLIProblem("invalid", "Invalid value for \(key). See describe for allowed values.")
        }
        return checked
    }

    static func field<Value>(_ key: String, _ path: WritableKeyPath<Root, Value>, _ type: CLISettingType,
                             _ help: String, default initial: @escaping (CLIContext) -> JSONValue,
                             protection: String = "no", needs: String? = nil, covers: String? = nil,
                             read: @escaping (Value) -> JSONValue,
                             decode: @escaping (JSONValue, CLIContext) -> Value) -> Self {
        Self(key: key, type: type, help: help, defaultValue: initial, protection: protection,
             needs: needs, covers: covers ?? key, read: { read($0[keyPath: path]) },
             write: { root, value, context in root[keyPath: path] = decode(value, context) },
             copy: { root, source in root[keyPath: path] = source[keyPath: path] })
    }

    static func flag(_ key: String, _ path: WritableKeyPath<Root, Bool>, _ initial: Bool, _ help: String,
                     protection: String = "no", needs: String? = nil) -> Self {
        field(key, path, .flag, help, default: { _ in .bool(initial) }, protection: protection, needs: needs,
              read: JSONValue.bool, decode: { value, _ in value.bool ?? initial })
    }

    static func number(_ key: String, _ path: WritableKeyPath<Root, Int>, _ initial: Int, _ range: ClosedRange<Int>,
                       _ help: String, protection: String = "no") -> Self {
        field(key, path, .number(range), help, default: { _ in CLIOutput.number(initial) },
              protection: protection, read: CLIOutput.number, decode: { value, _ in
                  guard case let .number(number) = value else { return initial }
                  return Int(exactly: number) ?? initial
              })
    }

    static func choice<Value>(_ key: String, _ path: WritableKeyPath<Root, Value>, _ initial: Value, _ help: String) -> Self
    where Value: RawRepresentable & CaseIterable, Value.RawValue == String {
        field(key, path, .choice(Value.allCases.map(\.rawValue)), help, default: { _ in .string(initial.rawValue) },
              read: { .string($0.rawValue) }, decode: { value, _ in value.rawString.flatMap(Value.init(rawValue:)) ?? initial })
    }

    static func optionalText(_ key: String, _ path: WritableKeyPath<Root, String?>, _ type: CLISettingType,
                             _ help: String, protection: String = "no", needs: String? = nil) -> Self {
        field(key, path, type, help, default: { _ in .null }, protection: protection, needs: needs,
              read: { $0.map(JSONValue.string) ?? .null }, decode: { value, _ in value.rawString })
    }
}

enum CLICatalog {
    static var settings: [CLIKey<Config>] {
        [
            .choice("bellOpens", \.bellOpens, .panel, "What clicking the bell opens."),
            .choice("groupRows", \.groupRows, .clickToExpand, "How rows open in grouped popups.")
        ] + PopupUrgency.allCases.map { urgency in
            .init(key: "alertStyles.\(urgency.rawValue)", type: .choice(AlertStyle.allCases.map(\.rawValue)),
                  help: "Popup style for this priority.", defaultValue: { _ in .string(urgency.defaultStyle.rawValue) },
                  protection: "no", needs: nil, covers: "alertStyles.\(urgency.rawValue)",
                  read: { .string($0.alertStyle(for: urgency).rawValue) },
                  write: { root, value, _ in
                      guard let style = value.rawString.flatMap(AlertStyle.init(rawValue:)),
                            style != root.alertStyle(for: urgency) else { return }
                      root.alertStyles[urgency] = style == urgency.defaultStyle ? nil : style
                  },
                  copy: { root, source in root.alertStyles[urgency] = source.alertStyles[urgency] })
        } + [
            .flag("quietHours.enabled", \.quietHours.enabled, true, "Cap sending priority during quiet hours.", protection: "off"),
            .field("quietHours.start", \.quietHours.start, .time, "Start of quiet hours.", default: { _ in .string("20:00") },
                   protection: "yes", read: JSONValue.string, decode: { value, _ in value.rawString ?? "20:00" }),
            .field("quietHours.end", \.quietHours.end, .time, "End of quiet hours.", default: { _ in .string("09:00") },
                   protection: "yes", read: JSONValue.string, decode: { value, _ in value.rawString ?? "09:00" }),
            .number("quietHours.maxPriority", \.quietHours.maxPriority, 4, 1...5, "Maximum sending priority during quiet hours.", protection: "up"),
            .field("publish.title", \.publish.title, .text("Text. Empty uses this computer's name."), "Default title for publishing.",
                   default: { .string($0.computerName) }, read: JSONValue.string, decode: { value, context in
                       if let text = value.rawString, !text.isEmpty { return text }
                       return context.computerName
                   }),
            .field("publish.deviceTag", \.publish.deviceTag, .tag, "Tag that identifies your own messages.",
                   default: { .string($0.defaultDeviceTag) }, protection: "yes", read: JSONValue.string,
                   decode: { value, context in value.rawString ?? context.defaultDeviceTag }),
            .optionalText("downloadDir", \.downloadDir, .folder, "Attachment download folder. Null uses Downloads/NtfyBar.", protection: "yes"),
            .init(key: "commands.allowProtected", type: .flag, help: "Whether commands may make protected changes.",
                  defaultValue: { _ in .bool(false) }, protection: "yes", needs: "Change this in Settings › General.",
                  covers: "commands.allowProtected", read: { .bool($0.commands.allowProtected) }, write: nil, copy: { _, _ in })
        ]
    }

    static func system(_ state: CLIState) -> [CLIKey<Config>] {
        let definitions: [(String, Bool, String, String, String?)] = [
            ("launchAtLogin", false, "Open NtfyBar at login.", "no", nil),
            ("sendToMenu", false, "Show NtfyBar in the Send to menu.", "no", nil),
            ("usageData", true, "Share anonymous usage data.", "on", "Only the user can turn this on in Settings › General."),
            ("updateCheck", true, "Check for updates automatically.", "off", nil),
            ("updateInstall", false, "Install updates automatically.", "off", nil)
        ]
        let available: Set<String> = state.live.map { Set($0.system.keys) }
            ?? ["launchAtLogin", "usageData", "updateCheck", "updateInstall"]
        return definitions.filter { available.contains($0.0) }.map { key, initial, help, protection, needs in
            .init(key: "system.\(key)", type: .flag, help: help, defaultValue: { _ in .bool(initial) },
                  protection: protection, needs: needs, covers: "", read: { _ in state.live?.system[key] ?? .null },
                  write: nil, copy: { _, _ in })
        }
    }

    static var topics: [CLIKey<TopicConfig>] {
        let readNeeded = "Commands must be allowed to read messages for this topic in Settings › Topics."
        return [
            .field("label", \.label, .text("Text."), "Label shown in the app.", default: { _ in .string("") },
                   protection: "yes", read: JSONValue.string, decode: { value, _ in value.rawString ?? "" }),
            .flag("enabled", \.enabled, true, "Subscribe to this topic.", protection: "off",
                  needs: "Turning on a topic that copies, downloads or runs automation is also protected.")
        ] + TopicConfig.priorities.flatMap { priority in
            let paths: [CLIKey<AlertBand>] = [
                .field("show", \.show, .choice(AlertBand.Show.allCases.map(\.rawValue)), "What to show for this priority.",
                       default: { _ in .string("notification") }, protection: "off", needs: "Changing to nothing or newly showing a popup with a plugin card is protected.",
                       read: { .string($0.rawValue) }, decode: { value, _ in value.rawString.flatMap(AlertBand.Show.init(rawValue:)) ?? .notification }),
                .number("timeoutSec", \.timeoutSec, 20, 0...3600, "Popup timeout in seconds. Zero stays open."),
                .optionalText("sound", \.sound, .sound, "Sound to play for this priority.")
            ]
            return paths.map { entry in
                let key = "alerts.\(priority).\(entry.key)"
                return CLIKey<TopicConfig>(
                    key: key, type: entry.type, help: entry.help, defaultValue: entry.defaultValue,
                    protection: entry.protection, needs: entry.needs, covers: key,
                    read: { entry.read($0.band(priority)) }, write: { topic, value, context in
                        var band = topic.band(priority)
                        entry.write?(&band, value, context)
                        topic.alerts[String(priority)] = band
                    }, copy: { topic, source in
                        var band = topic.band(priority)
                        entry.copy(&band, source.band(priority))
                        topic.alerts[String(priority)] = band
                    })
            }
        } + [
            .choice("popup.level", \.popup.level, .floating, "Which windows the popup appears over."),
            .choice("popup.position", \.popup.position, .topCenter, "Where the popup appears."),
            .flag("popup.showCopy", \.popup.showCopy, true, "Show the Copy button."),
            .flag("popup.showOpen", \.popup.showOpen, true, "Show the Open button."),
            .flag("copyToClipboard", \.copyToClipboard, false, "Copy message text to the clipboard.", protection: "on", needs: readNeeded),
            .flag("copyAttachment", \.copyAttachment, false, "Copy attachments.", protection: "on", needs: readNeeded),
            .flag("downloadAttachments", \.downloadAttachments, false, "Download attachments.", protection: "on", needs: readNeeded),
            .optionalText("copyLatestHotkey", \.copyLatestHotkey, .hotkey, "Shortcut that copies the latest message.", protection: "on", needs: readNeeded),
            .flag("processMissed", \.processMissed, false, "Process missed messages.", protection: "on"),
            .flag("inPanel", \.inPanel, true, "Include this topic in the panel."),
            .number("retention.count", \.retention.count, 500, 10...10000, "How many messages to keep.", protection: "down"),
            .number("retention.days", \.retention.days, 30, 1...365, "How many days to keep messages.", protection: "down"),
            .optionalText("runLatestHotkey", \.runLatestHotkey, .hotkey, "Shortcut that runs the command on the latest message.", protection: "yes"),
            .optionalText("sendClipboardHotkey", \.sendClipboardHotkey, .hotkey, "Shortcut that sends the clipboard.", protection: "yes",
                          needs: "Set it in Settings › Topics. Commands may clear it with the protected switch.")
        ]
    }

    static let structuralSettings: Set<String> = Set(
        settings.filter { $0.type.hasStructuredValue }.map(\.key)
        + topics.filter { $0.type.hasStructuredValue }.map(\.key)
    )

    static let notHere: [String: String] = [
        "servers": "Settings › Servers", "topics": "Settings › Topics", "pausedUntil": "pause and resume",
        "plugins.disabledIds": "plugins on and off", "plugins.grants": "Settings › Plugins › Permissions",
        "plugins.localFolders": "Settings › Plugins › Local folders", "plugins.marketplaces": "Settings › Plugins › Marketplaces",
        "plugins.installedFrom": "Plugin installation records", "launchAtLogin": "Legacy login item setting",
        "didRegisterLoginItem": "Login item migration", "publish.lastTopicId": "Publish window remembers the last topic",
        "schemaVersion": "Settings file migration", "topic.id": "Topic identity",
        "topic.serverId": "Settings › Topics › Server", "topic.topic": "Settings › Topics › Topic name",
        "topic.commandsReadFor": "Settings › Topics › Command line", "topic.commandsSendFor": "Settings › Topics › Command line",
        "topic.mutedUntil": "topics mute and unmute", "topic.command": "Settings › Topics › Command",
        "topic.runLatestCommand": "Settings › Topics › Run command on latest message",
        "topic.popup.card": "Settings › Topics › Popup card", "server.id": "Server identity",
        "server.url": "Settings › Servers › Address", "server.auth": "Settings › Servers › Sign-in",
        "server.loginFor": "The server origin of the sign-in", "rule.id": "Rule identity",
        "rule.name": "Settings › Rules › Name", "rule.enabled": "rules on and off", "rule.topicIds": "Settings › Rules › Topics",
        "rule.matchMode": "Settings › Rules › Match", "rule.conditions": "Settings › Rules › Conditions",
        "rule.actions": "Settings › Rules › Actions", "rule.skipTopicDefaults": "Settings › Rules › Topic plan"
    ]
}

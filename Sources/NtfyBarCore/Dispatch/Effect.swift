import Foundation

/// What should happen in response to a message. The Dispatcher decides (pure, unit-tested);
/// the app target's EffectPerformer does it (AppKit, notifications, processes).
public enum Effect: Equatable, Sendable {
    case notify(Message, label: String)
    case popup(PopupRequest)
    case pluginPopup(PluginPopupRequest)
    /// Flood guard: one popup per topic that counts what was collapsed into it.
    case summaryPopup(topicId: UUID, label: String, count: Int)
    case summaryNotification(topicId: UUID, label: String, count: Int)
    /// Flood guard: one banner when a burst starts; the rest wait in History.
    case floodNotification(topicId: UUID, label: String)
    case copy(String)
    /// Save the attachment to ~/Downloads/NtfyBar; `copyAfterSec` = copy the file to the clipboard that long after the text copy.
    case attachment(Message, copyAfterSec: Double?)
    case playSound(String)
    /// `output`: a rule's Run command extras (copy / notify with what it printed); nil = plain run.
    case runCommand(CommandSettings, Message, label: String, output: CommandOutput? = nil)
    case runShortcut(name: String, Message)
    case openURL(URL)
    case publish(PublishRequest)

    /// Pause suppresses everything that interrupts; storing, copying and publishing go on.
    var interrupts: Bool {
        switch self {
        case .notify, .popup, .pluginPopup, .summaryPopup, .summaryNotification, .floodNotification, .playSound, .runCommand, .runShortcut, .openURL: true
        case .copy, .attachment, .publish: false
        }
    }
}

extension Effect {
    /// A muted topic is quiet: no alerts, sounds or browser windows. Its commands still run (Pause stops those too).
    var isMutable: Bool {
        switch self {
        case .runCommand, .runShortcut: false
        default: interrupts
        }
    }
}

/// What a rule's Run command does once the command finishes. "Found" = exit 0 with non-empty
/// trimmed stdout; then `{output}` is that text in the templates.
public struct CommandOutput: Codable, Equatable, Sendable {
    public var copy: Bool
    public var title: String
    public var body: String
    public var emptyTitle: String
    public var emptyBody: String

    public init(copy: Bool = false, title: String = "", body: String = "", emptyTitle: String = "", emptyBody: String = "") {
        self.copy = copy
        self.title = title
        self.body = body
        self.emptyTitle = emptyTitle
        self.emptyBody = emptyBody
    }

    public struct Result: Equatable, Sendable {
        public var copy: String?
        public var notification: NotificationText?
    }

    /// Found → the output (when `copy`) and the output notification; failed or silent → the empty
    /// notification. A notification whose two templates are empty isn't posted.
    public func result(of r: CommandResult, message m: Message, label: String) -> Result {
        let out = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = r.succeeded && !out.isEmpty
        let (t, b) = found ? (title, body) : (emptyTitle, emptyBody)
        let render = { Template.render($0, message: m, topicLabel: label, extra: ["output": out]) }
        return Result(copy: found && copy ? out : nil,
                      notification: t.isEmpty && b.isEmpty ? nil : NotificationText(title: render(t), body: render(b)))
    }
}

public struct PopupRequest: Equatable, Sendable {
    public var message: Message
    public var label: String
    public var settings: PopupSettings
    public var extraButtons: [PopupButton]

    public init(message: Message, label: String, settings: PopupSettings, extraButtons: [PopupButton] = []) {
        self.message = message
        self.label = label
        self.settings = settings
        self.extraButtons = extraButtons
    }
}

public struct PopupButton: Equatable, Sendable, Codable {
    public enum Style: String, Codable, Sendable { case `default`, prominent, destructive }

    public var id: String
    public var label: String
    public var style: Style
    /// What a rule's extra button does: an http(s) URL to open, or a template copied to the clipboard.
    public var openURL: String?
    public var copy: String?

    public init(id: String, label: String, style: Style = .default, openURL: String? = nil, copy: String? = nil) {
        self.id = id
        self.label = label
        self.style = style
        self.openURL = openURL
        self.copy = copy
    }
}

public struct PublishRequest: Equatable, Sendable {
    public var topicId: UUID
    public var title: String?
    public var message: String
    public var priority: Int
    public var tags: [String]
    public var click: String?
    /// Seconds until ntfy delivers it (scheduled message); nil = now.
    public var delay: Int?
    /// Set = sent as a file attachment (PUT with these bytes); JSON can't carry a file.
    public var file: PublishFile?
    /// Adds ntfy's `copy` action: a one-tap Copy button for `message` on the phone.
    public var copyButton: Bool

    public init(topicId: UUID, title: String? = nil, message: String, priority: Int = 3, tags: [String] = [], click: String? = nil,
                delay: Int? = nil, file: PublishFile? = nil, copyButton: Bool = false) {
        self.topicId = topicId
        self.title = title
        self.message = message
        self.priority = priority
        self.tags = tags
        self.click = click
        self.delay = delay
        self.file = file
        self.copyButton = copyButton
    }
}

public struct PublishFile: Equatable, Sendable {
    public var name: String
    public var data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }
}

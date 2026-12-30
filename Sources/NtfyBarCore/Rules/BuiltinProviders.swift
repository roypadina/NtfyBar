import Foundation

/// Native conditions and actions. Only these (and the user's own topic command) can run
/// commands, open URLs or play sounds; plugin JavaScript goes through the permission bridge.
@MainActor
enum BuiltinProviders {
    static func register(in r: ProviderRegistry, regexMatch: @escaping (String, String) throws -> Bool = SafeRegex.matches) {
        // The engine keeps its registry across reloads. Both regex conditions share counts by exact pattern text.
        var timeouts: [Data: Int] = [:]
        func matches(_ text: String, _ pattern: String) throws -> Bool {
            let key = Data(pattern.utf8)
            let count = timeouts[key, default: 0]
            guard count < 3 else { return false }
            do {
                return try regexMatch(pattern, text)
            } catch SafeRegex.Failure.tooSlow {
                timeouts[key] = count + 1
                throw ProviderError.failed("regex took too long on this message (skipped)")
            } catch {
                throw ProviderError.badParams("invalid regex")
            }
        }
        func condition(_ id: String, _ name: String, _ description: String, _ params: [ParamSpec] = [],
                       _ fn: @escaping ProviderRegistry.Condition) {
            r.register(ProviderDescriptor(id: id, kind: .condition, name: name, description: description, params: params), condition: fn)
        }
        func action(_ id: String, _ name: String, _ description: String, _ params: [ParamSpec] = [],
                    _ fn: @escaping ProviderRegistry.Action) {
            r.register(ProviderDescriptor(id: id, kind: .action, name: name, description: description, params: params), action: fn)
        }

        // MARK: conditions

        condition("builtin.priority", localized("Priority"), localized("Compare the message priority (1 min … 5 urgent)."),
                  [ParamSpec("op", localized("Comparison"), .choice, choices: [">=", "==", "<="]), ParamSpec("value", localized("Priority"), .number, placeholder: "4")]) { ctx, p in
            let value = p.int("value") ?? 3
            switch p.string("op") ?? ">=" {
            case "==": return ctx.message.priority == value
            case "<=": return ctx.message.priority <= value
            default: return ctx.message.priority >= value
            }
        }
        condition("builtin.titleContains", localized("Title contains"), localized("Case-insensitive text in the title."),
                  [ParamSpec("needle", localized("Text"))]) { ctx, p in
            (ctx.message.title ?? "").localizedCaseInsensitiveContains(try p.required("needle"))
        }
        condition("builtin.titleRegex", localized("Title matches regex"), localized("Regular expression on the title."),
                  [ParamSpec("pattern", localized("Pattern"))]) { ctx, p in
            try matches(ctx.message.title ?? "", p.required("pattern"))
        }
        condition("builtin.messageContains", localized("Message contains"), localized("Case-insensitive text in the message body."),
                  [ParamSpec("needle", localized("Text"))]) { ctx, p in
            ctx.message.body.localizedCaseInsensitiveContains(try p.required("needle"))
        }
        condition("builtin.messageRegex", localized("Message matches regex"), localized("Regular expression on the message body."),
                  [ParamSpec("pattern", localized("Pattern"))]) { ctx, p in
            try matches(ctx.message.body, p.required("pattern"))
        }
        condition("builtin.hasTag", localized("Has tag"), localized("The message carries this tag."), [ParamSpec("tag", localized("Tag"))]) { ctx, p in
            let tag = try p.required("tag")
            return ctx.message.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
        }
        condition("builtin.hasClick", localized("Has click URL"), localized("The message has a click URL.")) { ctx, _ in
            !(ctx.message.ntfy.click ?? "").isEmpty
        }
        condition("builtin.hasAttachment", localized("Has attachment"), localized("The message has an attachment.")) { ctx, _ in
            ctx.message.ntfy.attachment != nil
        }
        condition("builtin.isJSON", localized("Message is JSON"), localized("The message body is a JSON object or array.")) { ctx, _ in
            guard let v = JSONValue.parse(ctx.message.body) else { return false }
            if case .object = v { return true }
            if case .array = v { return true }
            return false
        }

        // MARK: actions

        action("builtin.notify", localized("Show notification"), localized("Post a macOS notification.")) { ctx, _ in
            ActionOutput([.notify(ctx.message, label: ctx.topic.localizedLabel)])
        }
        action("builtin.popup", localized("Show popup"), localized("Show NtfyBar's popup, with optional overrides and extra buttons."),
               [ParamSpec("timeoutSec", localized("Timeout (s, 0 = stays)"), .number, placeholder: "20"),
                ParamSpec("level", localized("Level"), .choice, choices: PopupSettings.Level.allCases.map(\.rawValue)),
                ParamSpec("position", localized("Position"), .choice, choices: PopupSettings.Position.allCases.map(\.rawValue)),
                ParamSpec("buttonLabel", localized("Extra button label"), placeholder: localized("Open dashboard")),
                ParamSpec("buttonURL", localized("Extra button URL template"), placeholder: "https://example.com/?q={title}")]) { ctx, p in
            var s = ctx.topic.popup.settings(timeoutSec: ctx.topic.band(ctx.message.priority).timeoutSec)
            if let t = p.int("timeoutSec") { s.timeoutSec = max(0, t) }
            if let l = p.string("level").flatMap(PopupSettings.Level.init(rawValue:)) { s.level = l }
            if let pos = p.string("position").flatMap(PopupSettings.Position.init(rawValue:)) { s.position = pos }
            var buttons: [PopupButton] = []
            if let label = p.string("buttonLabel"), !label.isEmpty, let tpl = p.string("buttonURL") {
                let url = Template.render(tpl, message: ctx.message, topicLabel: ctx.label, urlEncode: true)
                guard SafeOpen.url(url) != nil else { throw ProviderError.badParams("buttonURL must be an http(s) URL") }
                buttons.append(PopupButton(id: "rule-button", label: label, openURL: url))
            }
            return ActionOutput([.popup(PopupRequest(message: ctx.message, label: ctx.topic.localizedLabel, settings: s, extraButtons: buttons))])
        }
        action("builtin.copy", localized("Copy to clipboard"), localized("Copy the message, title, click URL, JSON or a template."),
               [ParamSpec("what", localized("What"), .choice, choices: ["message", "title", "click", "json", "template"]),
                ParamSpec("template", localized("Template"), placeholder: "{title}: {message}")]) { ctx, p in
            let m = ctx.message
            let text: String
            switch p.string("what") ?? "message" {
            case "title": text = m.title ?? ""
            case "click": text = m.ntfy.click ?? ""
            case "json": text = m.raw
            case "template": text = Template.render(try p.required("template"), message: m, topicLabel: ctx.label)
            default: text = m.body
            }
            return ActionOutput([.copy(text)])
        }
        action("builtin.runCommand", localized("Run command"), localized("Run a shell command. Message data arrives in NTFY_* variables and on stdin."),
               [ParamSpec("command", localized("Command"), placeholder: "say \"$NTFY_TITLE\""),
                ParamSpec("timeoutSec", localized("Timeout (s)"), .number, placeholder: "30"),
                ParamSpec("notifyOnFailure", localized("Notify on failure"), .bool, boolDefault: true),
                ParamSpec("copyOutput", localized("Copy what it prints"), .bool),
                ParamSpec("outputTitle", localized("Printed something: notification title"), placeholder: localized("Code {output} copied")), // l10n: Keep the template token {output}.
                ParamSpec("outputBody", localized("Printed something: notification text"), placeholder: "{message}"),
                ParamSpec("emptyTitle", localized("Printed nothing or failed: notification title"), placeholder: "{topicLabel}"),
                ParamSpec("emptyBody", localized("Printed nothing or failed: notification text"), placeholder: "{message}")]) { ctx, p in
            let cmd = CommandSettings(command: try p.required("command"), timeoutSec: max(1, p.int("timeoutSec") ?? 30),
                                      notifyOnFailure: p.bool("notifyOnFailure") ?? true)
            let output = CommandOutput(copy: p.bool("copyOutput") ?? false, title: p.string("outputTitle") ?? "",
                                       body: p.string("outputBody") ?? "", emptyTitle: p.string("emptyTitle") ?? "",
                                       emptyBody: p.string("emptyBody") ?? "")
            return ActionOutput([.runCommand(cmd, ctx.message, label: ctx.label, output: output == CommandOutput() ? nil : output)])
        }
        action("builtin.openClick", localized("Open click URL"), localized("Open the message's click URL (http/https only).")) { ctx, _ in
            guard let url = SafeOpen.url(ctx.message.ntfy.click) else { return ActionOutput() }
            return ActionOutput([.openURL(url)])
        }
        action("builtin.openURL", localized("Open URL"), localized("Open a URL built from a template; values are URL-encoded."),
               [ParamSpec("template", localized("URL template"), placeholder: "https://example.com/search?q={title}")]) { ctx, p in
            let text = Template.render(try p.required("template"), message: ctx.message, topicLabel: ctx.label, urlEncode: true)
            guard let url = SafeOpen.url(text) else { throw ProviderError.badParams("template must produce an http(s) URL") }
            return ActionOutput([.openURL(url)])
        }
        action("builtin.publish", localized("Publish message"), localized("Publish to one of your topics (quiet hours apply)."),
               [ParamSpec("topicId", localized("Topic"), .topic), ParamSpec("title", localized("Title template")),
                ParamSpec("message", localized("Message template"), placeholder: localized("Seen: {title}")), // l10n: Keep the template token {title}.
                ParamSpec("priority", localized("Priority"), .number, placeholder: "3"), ParamSpec("tags", localized("Tags (comma-separated)"))]) { ctx, p in
            guard let id = p.string("topicId").flatMap(UUID.init(uuidString:)), ctx.config.publishTarget(id) != nil else {
                throw ProviderError.badParams("topicId must be one of your topics, on a server with a valid address and sign-in")
            }
            let title = p.string("title").map { Template.render($0, message: ctx.message, topicLabel: ctx.label) }
            let req = PublishRequest(topicId: id, title: title?.isEmpty == true ? nil : title,
                                     message: Template.render(try p.required("message"), message: ctx.message, topicLabel: ctx.label),
                                     priority: min(5, max(1, p.int("priority") ?? 3)),
                                     tags: (p.string("tags") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            return ActionOutput([.publish(req)])
        }
        action("builtin.runShortcut", localized("Run Shortcut"), localized("Run a macOS Shortcut with the message as input."),
               [ParamSpec("name", localized("Shortcut name"))]) { ctx, p in
            let name = try p.required("name")
            guard !name.hasPrefix("-") else { throw ProviderError.badParams("a Shortcut name can't start with -") }
            return ActionOutput([.runShortcut(name: name, ctx.message)])
        }
        action("builtin.playSound", localized("Play sound"), localized("Play a system sound (e.g. Glass, Basso, Ping)."),
               [ParamSpec("name", localized("Sound name"), placeholder: "Glass")]) { _, p in
            ActionOutput([.playSound(try p.required("name"))])
        }
        action("builtin.ignore", localized("Skip the topic's plan"), localized("Don't run the topic's plan for this message (same as Instead with no actions).")) { _, _ in
            ActionOutput(suppressDefaults: true)
        }
    }
}

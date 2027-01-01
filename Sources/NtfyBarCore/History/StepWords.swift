import Foundation

public enum StepWords {
    public static func sentence(_ step: NoticeStep, ownNoticeKind: String? = nil) -> String {
        switch (ownNoticeKind, step.what, step.code) {
        case ("files", .joined, "saved"): return localized("One more file was saved")
        case ("files", .acted, "folder"): return localized("You opened the folder")
        case (_, .snoozed, "updateLater"):
            if let until = step.until { return localized("You put it off until \(dayAndTime(until, from: step.at))") }
        case (_, .acted, "updateOpened"): return localized("You opened What's New")
        default: break
        }
        switch step.what {
        case .shown:
            switch step.code {
            case "banner": return localized("Sent to Notification Center")
            case "popup": return localized("Shown as a pop-up")
            default: return localized("Shown")
            }
        case .shownAgain:
            return step.who == .you ? localized("You showed it again") : localized("Shown again")
        case .notShown:
            switch step.code {
            case "away": return localized("Not shown: NtfyBar was away")
            case "flood": return localized("Not shown: many messages at once")
            case "muted": return localized("Not shown: topic muted")
            case "paused": return localized("Not shown: notifications were paused")
            case "off": return localized("No pop-up or notification set for it")
            default: return localized("Not shown")
            }
        case .snoozed:
            guard let until = step.until else { return localized("You snoozed it") }
            switch until.timeIntervalSince(step.at) {
            case 900: return localized("You snoozed it for 15 minutes")
            case 3600: return localized("You snoozed it for 1 hour")
            case 14_400: return localized("You snoozed it for 4 hours")
            default: return localized("You snoozed it until \(dayAndTime(until, from: step.at))")
            }
        case .acted:
            return action(step)
        case .dismissed:
            return localized("You dismissed it")
        case .closed where step.who == .you:
            return localized("You closed it")
        case .closed, .timedOut:
            return localized("Closed by itself")
        case .runStarted:
            switch step.code {
            case "command": return localized("Its command started")
            case "shortcut": return localized("Its shortcut started")
            default: return localized("Something happened to it")
            }
        case .runFailed:
            switch step.code {
            case "command": return localized("Its command failed")
            case "shortcut": return localized("Its shortcut failed")
            case "timeout": return localized("Its command took too long")
            default: return localized("Something happened to it")
            }
        case .joined:
            switch step.code {
            case "saved": return localized("Its file was saved")
            case "savedCopied": return localized("Its file was saved and copied")
            case "fileFailed": return localized("Its file could not be downloaded")
            case "output": return localized("The result of its command was shown")
            case "buttonFailed": return localized("The button did not work")
            default: return localized("More news joined it")
            }
        case .interrupted:
            return localized("Interrupted: NtfyBar was closed")
        default:
            return localized("Something happened to it")
        }
    }

    private static func action(_ step: NoticeStep) -> String {
        switch (step.who, step.code) {
        case (.you, "opened"): return localized("You opened it")
        case (.you, "copied"): return localized("You copied it")
        case (.you, "agent"): return localized("You copied it for an agent")
        case (.you, "read"): return localized("You read it")
        case (.you, "unread"): return localized("You marked it unread")
        case (.you, "file"): return localized("You downloaded its file")
        case (.you, "fileCopied"): return localized("You copied its file")
        case (.you, "folder"): return localized("You opened its folder")
        case (.you, "button"): return localized("You pressed its button")
        case (.you, "link"): return localized("You opened a link in it")
        case (.rule, "copied"): return localized("Copied to the clipboard by itself")
        case (.rule, "opened"): return localized("Opened by itself")
        case (.rule, "forwarded"): return localized("Sent on to another topic")
        case (.you, _): return localized("You acted on it")
        default: return localized("Something happened to it")
        }
    }

    /// As the Mac writes times (12 or 24 hours), with the weekday on another day.
    fileprivate static func dayAndTime(_ date: Date, from reference: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDate(date, inSameDayAs: reference) ? time : "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }
}

public struct MessageStatus: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case snoozed, missed, failed, handled, quiet }
    public let kind: Kind
    public let text: String

    public static func of(steps: [NoticeStep], read: Bool, backAt: Date?, showing: Bool) -> MessageStatus? {
        of(steps: steps, read: read, backAt: backAt, showing: showing, now: Date())
    }

    static func of(steps: [NoticeStep], read: Bool, backAt: Date?, showing: Bool, now: Date) -> MessageStatus? {
        decision(steps: steps, read: read, backAt: backAt, showing: showing, now: now)?.status
    }

    /// The step that supplies the status also supplies its symbol.
    public static func decision(steps: [NoticeStep], read: Bool, backAt: Date?, showing: Bool,
                                now: Date = Date()) -> (status: MessageStatus, step: NoticeStep?)? {
        if let backAt {
            let when = StepWords.dayAndTime(backAt, from: now)
            return (MessageStatus(kind: .snoozed, text: Calendar.current.isDate(backAt, inSameDayAs: now) ? localized("Back at \(when)") : localized("Back \(when)")), nil)
        }
        guard !showing else { return nil }
        let entry = NoticeEntry(kind: "", title: "", steps: steps.filter {
            $0.what != .acted || ($0.code != "unread" && ($0.code != "read" || read))
        })
        guard let deciding = entry.outcomeStep else { return nil }
        let kind: Kind
        switch entry.outcome(showing: false) {
        case .showing: return nil
        case .snoozed:
            guard let newest = entry.steps.last, newest.what != .snoozed else { return nil }
            return (MessageStatus(kind: .quiet, text: StepWords.sentence(newest)), newest)
        case .missed:
            if !read {
                let text = deciding.what == .timedOut ? localized("Missed: closed by itself") : localized("Missed: notifications were paused")
                return (MessageStatus(kind: .missed, text: text), deciding)
            }
            kind = .quiet
        case .failed: kind = .failed
        case .handled: kind = .handled
        case .quiet: kind = .quiet
        }
        if deciding.what == .shown || deciding.what == .snoozed ||
            (deciding.what == .notShown && deciding.code == "off") ||
            (deciding.what == .acted && deciding.code == "read") { return nil }
        return (MessageStatus(kind: kind, text: StepWords.sentence(deciding)), deciding)
    }
}

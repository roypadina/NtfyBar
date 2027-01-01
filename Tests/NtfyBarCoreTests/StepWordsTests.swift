import Foundation
import Testing
@testable import NtfyBarCore

@Suite("Notification history words")
struct StepWordsTests {
    private func step(_ what: NoticeStep.What, _ code: String? = nil, _ who: NoticeStep.Who = .app) -> NoticeStep {
        NoticeStep(what: what, who: who, code: code, name: "Not part of the sentence")
    }

    @Test func allFixedSentences() {
        let cases: [(NoticeStep, String)] = [
            (step(.shown, "banner"), "Sent to Notification Center"),
            (step(.shown, "popup"), "Shown as a pop-up"),
            (step(.shown), "Shown"),
            (step(.shownAgain), "Shown again"),
            (step(.shownAgain, nil, .you), "You showed it again"),
            (step(.notShown, "away"), "Not shown: NtfyBar was away"),
            (step(.notShown, "flood"), "Not shown: many messages at once"),
            (step(.notShown, "muted"), "Not shown: topic muted"),
            (step(.notShown, "paused"), "Not shown: notifications were paused"),
            (step(.notShown, "off"), "No pop-up or notification set for it"),
            (step(.notShown), "Not shown"),
            (step(.snoozed, nil, .you), "You snoozed it"),
            (step(.acted, "opened", .you), "You opened it"),
            (step(.acted, "copied", .you), "You copied it"),
            (step(.acted, "agent", .you), "You copied it for an agent"),
            (step(.acted, "read", .you), "You marked it read"),
            (step(.acted, "unread", .you), "You marked it unread"),
            (step(.acted, "file", .you), "You downloaded its file"),
            (step(.acted, "fileCopied", .you), "You copied its file"),
            (step(.acted, "folder", .you), "You opened its folder"),
            (step(.acted, "button", .you), "You pressed its button"),
            (step(.acted, "link", .you), "You opened a link in it"),
            (step(.acted, "future", .you), "You acted on it"),
            (step(.acted, "copied", .rule), "Copied to the clipboard by itself"),
            (step(.acted, "opened", .rule), "Opened by itself"),
            (step(.acted, "forwarded", .rule), "Sent on to another topic"),
            (step(.acted, "future", .rule), "Something happened to it"),
            (step(.dismissed), "You dismissed it"),
            (step(.closed), "Closed by itself"),
            (step(.timedOut), "Closed by itself"),
            (step(.runStarted, "command", .rule), "Its command started"),
            (step(.runStarted, "shortcut", .rule), "Its shortcut started"),
            (step(.runStarted, "future", .rule), "Something happened to it"),
            (step(.runFailed, "command", .rule), "Its command failed"),
            (step(.runFailed, "shortcut", .rule), "Its shortcut failed"),
            (step(.runFailed, "timeout", .rule), "Its command took too long"),
            (step(.joined, "saved"), "Its file was saved"),
            (step(.joined, "savedCopied"), "Its file was saved and copied"),
            (step(.joined, "fileFailed"), "Its file could not be downloaded"),
            (step(.joined, "output"), "The result of its command was shown"),
            (step(.joined, "buttonFailed"), "The button did not work"),
            (step(.joined), "More news joined it"),
            (step(.interrupted, "quit"), "Interrupted: NtfyBar was closed"),
            (step(.init(rawValue: "future")), "Something happened to it")
        ]
        for (step, words) in cases { #expect(StepWords.sentence(step) == words) }
    }

    @Test func snoozeDurationsAndDates() throws {
        let calendar = Calendar.current
        let now = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 14)))
        let clock = now.addingTimeInterval(5400).formatted(date: .omitted, time: .shortened)  // 15:30 or 3:30 PM, as the Mac has it
        let saturday = now.addingTimeInterval(86_400).formatted(.dateTime.weekday(.abbreviated))
        let cases: [(TimeInterval, String)] = [
            (900, "for 15 minutes"), (3600, "for 1 hour"), (14_400, "for 4 hours"),
            (5400, "until \(clock)"), (25.5 * 3600, "until \(saturday) \(clock)")
        ]
        for (duration, words) in cases {
            let step = NoticeStep(at: now, what: .snoozed, who: .you, until: now.addingTimeInterval(duration))
            #expect(StepWords.sentence(step) == "You snoozed it \(words)")
        }
        #expect(MessageStatus.of(steps: [], read: false, backAt: now.addingTimeInterval(5400), showing: true, now: now)
            == MessageStatus(kind: .snoozed, text: "Back at \(clock)"))
        #expect(MessageStatus.of(steps: [], read: false, backAt: now.addingTimeInterval(25.5 * 3600), showing: false, now: now)
            == MessageStatus(kind: .snoozed, text: "Back \(saturday) \(clock)"))
    }

    @Test func closedRowUsesKitOutcomeAndHidesRoutineSteps() {
        func status(_ steps: [NoticeStep], read: Bool = false, showing: Bool = false) -> MessageStatus? {
            MessageStatus.of(steps: steps, read: read, backAt: nil, showing: showing)
        }
        let shown = step(.shown, "popup")
        let timeout = step(.timedOut)
        let paused = step(.notShown, "paused")
        let unread = step(.acted, "unread", .you)
        let read = step(.acted, "read", .you)
        let opened = step(.acted, "opened", .you)
        let failed = step(.runFailed, "timeout", .rule)
        let snooze = NoticeStep(what: .snoozed, who: .you, until: Date().addingTimeInterval(-60))
        #expect(status([]) == nil)
        #expect(status([failed], showing: true) == nil)
        #expect(status([shown]) == nil)
        #expect(status([step(.notShown, "off")]) == nil)
        #expect(status([shown, read], read: true) == nil)
        #expect(status([timeout, read, unread]) == MessageStatus(kind: .missed, text: "Missed: closed by itself"))
        #expect(status([paused]) == MessageStatus(kind: .missed, text: "Missed: notifications were paused"))
        #expect(status([timeout], read: true) == MessageStatus(kind: .quiet, text: "Closed by itself"))
        #expect(status([paused], read: true) == MessageStatus(kind: .quiet, text: "Not shown: notifications were paused"))
        #expect(status([opened, timeout]) == MessageStatus(kind: .quiet, text: "Closed by itself"))
        #expect(status([failed, shown]) == MessageStatus(kind: .failed, text: "Its command took too long"))
        #expect(status([opened, read, unread]) == MessageStatus(kind: .handled, text: "You opened it"))
        #expect(status([step(.shownAgain)]) == MessageStatus(kind: .quiet, text: "Shown again"))
        #expect(status([step(.dismissed)]) == MessageStatus(kind: .quiet, text: "You dismissed it"))
        #expect(status([snooze]) == nil)
        #expect(status([snooze, step(.interrupted, "quit")]) == MessageStatus(kind: .quiet, text: "Interrupted: NtfyBar was closed"))
    }
}

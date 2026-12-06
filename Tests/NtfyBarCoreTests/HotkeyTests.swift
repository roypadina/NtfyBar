import Foundation
import Testing
@testable import NtfyBarCore

@Suite("Hotkeys")
struct HotkeyTests {
    @Test func parsesAndFormats() throws {
        let h = try #require(Hotkey("ctrl+opt+shift+cmd+s"))
        #expect(h.keyCode == 1)
        #expect(h.modifiers == [.control, .option, .shift, .command])
        #expect(h.text == "ctrl+opt+shift+cmd+s")
        #expect(h.symbols == "⌃⌥⇧⌘S")
        // Any order, case, spaces and aliases → the same canonical text.
        #expect(Hotkey(" Shift + Command + Option + Control + S ")?.text == "ctrl+opt+shift+cmd+s")
        #expect(Hotkey("alt+f5")?.symbols == "⌥F5")
        #expect(Hotkey("cmd+space")?.symbols == "⌘Space")
        #expect(Hotkey("ctrl+0")?.keyCode == 29)
        #expect(Hotkey(keyCode: 1, modifiers: [.command, .control]) == Hotkey("ctrl+cmd+s"))
    }

    @Test func refusesWhatCantBeAGlobalShortcut() {
        for bad in ["", "s", "shift+s", "ctrl+", "ctrl+ss", "hyper+s", "ctrl+opt", "ctrl+s+x", "ctrl++s", "ctrl+;"] {
            #expect(Hotkey(bad) == nil, "\(bad)")
        }
        #expect(Hotkey(keyCode: 1, modifiers: [.shift]) == nil)
        #expect(Hotkey(keyCode: 999, modifiers: [.command]) == nil)
    }

    @Test func oldTopicWithoutShortcutsLoadsAndSavesWithoutThem() throws {
        let json = #"{"topics":[{"topic":"ntfybar-9f3a1c7b2e","label":"Builds","copyToClipboard":true}]}"#
        let c = try ConfigStore.decoder.decode(Config.self, from: Data(json.utf8))
        #expect(c.topics[0].copyLatestHotkey == nil)
        #expect(c.topics[0].runLatestHotkey == nil)
        #expect(c.topics[0].runLatestCommand == nil)
        #expect(c.topics[0].copyToClipboard)
        let out = String(decoding: try ConfigStore.encoder.encode(c), as: UTF8.self)
        #expect(!out.contains("Hotkey") && !out.contains("runLatestCommand"))
    }

    @Test func shortcutFieldsRoundTripAndBadValuesNeverWipeTheTopic() throws {
        var c = Config()
        var t = TopicConfig(serverId: c.servers[0].id, topic: "ntfybar-9f3a1c7b2e", label: "SMS")
        t.copyLatestHotkey = "ctrl+opt+shift+cmd+s"
        t.runLatestHotkey = "ctrl+opt+shift+cmd+c"
        t.runLatestCommand = "~/bin/find-code"
        c.topics = [t]
        let back = try ConfigStore.decoder.decode(Config.self, from: ConfigStore.encoder.encode(c))
        #expect(back == c)

        // A wrong type drops only that field; an unusable string is kept (and reported by HotkeyPlan).
        let json = #"{"topics":[{"topic":"ntfybar-9f3a1c7b2e","label":"SMS","copyLatestHotkey":42,"runLatestHotkey":"banana"}]}"#
        let odd = try ConfigStore.decoder.decode(Config.self, from: Data(json.utf8))
        #expect(odd.topics.count == 1)
        #expect(odd.topics[0].label == "SMS")
        #expect(odd.topics[0].copyLatestHotkey == nil)
        #expect(odd.topics[0].runLatestHotkey == "banana")
    }

    @Test func planRegistersEnabledTopicsAndReportsProblems() {
        var c = Config()
        let s = c.servers[0].id
        var a = TopicConfig(serverId: s, topic: "ntfybar-aaaaaaaaaa", label: "A")
        a.copyLatestHotkey = "ctrl+opt+shift+cmd+s"
        a.runLatestHotkey = "ctrl+opt+shift+cmd+c"  // no command
        var b = TopicConfig(serverId: s, topic: "ntfybar-bbbbbbbbbb", label: "B")
        b.copyLatestHotkey = "cmd+opt+ctrl+shift+S"  // same combo as A, other spelling
        b.runLatestHotkey = "nope"
        var off = TopicConfig(serverId: s, topic: "ntfybar-cccccccccc", label: "Off")
        off.enabled = false
        off.copyLatestHotkey = "ctrl+opt+shift+cmd+s"
        var d = TopicConfig(serverId: s, topic: "ntfybar-dddddddddd", label: "D")
        d.runLatestHotkey = "ctrl+cmd+1"
        d.runLatestCommand = "  ~/bin/find-code "
        c.topics = [a, b, off, d]

        let plan = HotkeyPlan(config: c)
        #expect(plan.bindings.map(\.slot) == [HotkeySlot(topicId: a.id, action: .copyLatest), HotkeySlot(topicId: d.id, action: .runLatest)])
        #expect(plan.problems[HotkeySlot(topicId: a.id, action: .runLatest)] == "Add a command to run.")
        #expect(plan.problems[HotkeySlot(topicId: b.id, action: .copyLatest)]?.contains("already used for Copy latest message in A") == true)
        #expect(plan.problems[HotkeySlot(topicId: b.id, action: .runLatest)]?.contains("nope") == true)
        #expect(plan.problems.count == 3)  // the disabled topic's duplicate is not a problem

        c.topics[0].copyLatestHotkey = nil  // removing A's frees the combo for B
        #expect(HotkeyPlan(config: c).bindings.contains { $0.slot == HotkeySlot(topicId: b.id, action: .copyLatest) })
    }

    @Test func sendClipboardShortcutRoundTripsBindsWithoutACommandAndClashesAcrossTopics() throws {
        var c = Config()
        let s = c.servers[0].id
        var a = TopicConfig(serverId: s, topic: "ntfybar-aaaaaaaaaa", label: "A")
        a.sendClipboardHotkey = "ctrl+opt+cmd+v"
        var b = TopicConfig(serverId: s, topic: "ntfybar-bbbbbbbbbb", label: "B")
        b.copyLatestHotkey = "ctrl+opt+cmd+v"  // same combo, other action
        c.topics = [a, b]

        let back = try JSONDecoder().decode(TopicConfig.self, from: JSONEncoder().encode(a))
        #expect(back.hotkey(.sendClipboard) == "ctrl+opt+cmd+v")
        let plan = HotkeyPlan(config: c)
        #expect(plan.bindings.map(\.slot) == [HotkeySlot(topicId: a.id, action: .sendClipboard)])
        #expect(plan.problems[HotkeySlot(topicId: b.id, action: .copyLatest)]?.contains("already used for Send clipboard to this topic in A") == true)
    }

    @Test @MainActor func copyLatestTakesTheNewestMessageOfThatTopic() throws {
        let dir = tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(url: dir.appendingPathComponent("history.sqlite"))
        let sms = UUID(), other = UUID()
        #expect(HotkeyAction.copyOutcome(store.recent(topicId: sms, limit: 1).first, label: "SMS")
            == .init(copy: nil, feedback: "No messages yet in SMS"))

        _ = store.insert(makeMessage(topicId: sms, id: "new", time: 300, title: "+972 50", body: "Code 481516"))
        _ = store.insert(makeMessage(topicId: sms, id: "old", time: 100, title: "Bank", body: "Code 111111"))  // arrives later, older ntfy time
        _ = store.insert(makeMessage(topicId: other, id: "x", time: 900, body: "not this topic"))
        let o = HotkeyAction.copyOutcome(store.recent(topicId: sms, limit: 1).first, label: "SMS")
        #expect(o == .init(copy: "Code 481516", feedback: "Copied: +972 50"))
        #expect(!o.feedback.contains("481516"))
    }

    @Test func copyOutcomeFallsBackToTitleThenLabel() {
        let id = UUID()
        #expect(HotkeyAction.copyOutcome(makeMessage(topicId: id, title: "Only a title", body: ""), label: "L")
            == .init(copy: "Only a title", feedback: "Copied: Only a title"))
        #expect(HotkeyAction.copyOutcome(makeMessage(topicId: id, title: nil, body: "Code 1234"), label: "L")
            == .init(copy: "Code 1234", feedback: "Copied: L"))
        #expect(HotkeyAction.copyOutcome(makeMessage(topicId: id, title: "", body: ""), label: "L")
            == .init(copy: nil, feedback: "Nothing to copy in L"))
    }

    @Test func commandOutcome() {
        func r(_ code: Int32, _ out: String, _ err: String = "", timedOut: Bool = false) -> HotkeyAction.Outcome {
            HotkeyAction.commandOutcome(CommandResult(exitCode: code, timedOut: timedOut, stdout: out, stderr: err))
        }
        #expect(r(0, "481516\n") == .init(copy: "481516", feedback: "Copied (6 characters)"))
        #expect(r(0, "abcdefghijklmnopqrstuvwxyz") == .init(copy: "abcdefghijklmnopqrstuvwxyz", feedback: "Copied (26 characters)"))
        #expect(r(0, " \n") == .init(copy: nil, feedback: "No code found"))
        #expect(r(1, "", "\n  no digits in message \nsecond line") == .init(copy: nil, feedback: "no digits in message"))
        #expect(r(2, "partial") == .init(copy: nil, feedback: "No code found"))
        #expect(r(15, "", timedOut: true) == .init(copy: nil, feedback: "The command timed out"))
    }

    @Test func runLatestCommandGetsTheMessageOnStdinNotInTheCommandLine() async {
        var topic = TopicConfig(serverId: UUID(), topic: "ntfybar-9f3a1c7b2e", label: "SMS")
        topic.runLatestCommand = #"grep -oE '[0-9]{6}'; printf '%s' "$NTFY_TITLE" >&2"#
        let m = makeMessage(topicId: topic.id, title: "Bank", body: "Your code is 481516; $(echo pwned)")
        let result = await CommandRunner.run(CommandSettings(command: topic.runLatestCommand!, timeoutSec: 60), message: m, topic: topic)
        #expect(HotkeyAction.commandOutcome(result).copy == "481516")
        #expect(result.stderr == "Bank")
    }
}

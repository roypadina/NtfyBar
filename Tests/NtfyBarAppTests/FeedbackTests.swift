import AppKit
import NtfyBarCore
import XCTest
@testable import NtfyBarApp

final class FeedbackPromptTests: XCTestCase {
    private let day: TimeInterval = 86400
    private let install = Date(timeIntervalSince1970: 1_800_000_000)

    private func may(_ s: FeedbackPromptState, days: Double, uses: Int = 20, other: Date? = nil) -> Bool {
        s.mayAsk(now: install.addingTimeInterval(days * day), installDate: install, uses: uses, otherCardShownAt: other)
    }

    func testFirstAskNeedsSevenDaysAndTenUses() {
        let s = FeedbackPromptState()
        XCTAssertFalse(may(s, days: 6.9))
        XCTAssertFalse(may(s, days: 8, uses: 9))
        XCTAssertTrue(may(s, days: 7, uses: 10))
    }

    func testSentBugHoldsTipAskUntilNewVersionOrThirtyDays() throws {
        var s = FeedbackPromptState()
        XCTAssertFalse(s.holdsSupportAsk(now: install, appVersion: "1.13.0"))
        s.recordBugSent(now: install, appVersion: "1.13.0")
        XCTAssertTrue(s.holdsSupportAsk(now: install.addingTimeInterval(29 * day), appVersion: "1.13.0"))
        XCTAssertFalse(s.holdsSupportAsk(now: install.addingTimeInterval(30 * day), appVersion: "1.13.0"))
        XCTAssertFalse(s.holdsSupportAsk(now: install.addingTimeInterval(day), appVersion: "1.13.1"))
        let decoded = try JSONDecoder().decode(FeedbackPromptState.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded, s)
        XCTAssertNil(try JSONDecoder().decode(FeedbackPromptState.self, from: Data("{}".utf8)).bugSentAt)
    }

    func testSixtyDaysBetweenAsksAndQuietAfterAnswers() {
        var s = FeedbackPromptState()
        let shown = install.addingTimeInterval(8 * day)
        s.recordShown(shown)
        s.record(.notNow, now: shown)
        XCTAssertFalse(may(s, days: 8 + 59))
        XCTAssertTrue(may(s, days: 8 + 60))
        s.record(.report(.bug), now: shown)
        XCTAssertFalse(may(s, days: 8 + 119))
        XCTAssertTrue(may(s, days: 8 + 120))
    }

    func testNeverIsForeverAndThreeAsksPerInstall() {
        var s = FeedbackPromptState()
        s.record(.never, now: install)
        XCTAssertFalse(may(s, days: 5000))
        s = FeedbackPromptState()
        for i in 0..<3 { s.recordShown(install.addingTimeInterval(Double(10 + i * 100) * day)) }
        XCTAssertFalse(may(s, days: 1000))
    }

    func testFourteenDaysAwayFromTheOtherCard() {
        let other = install.addingTimeInterval(10 * day)
        XCTAssertFalse(may(FeedbackPromptState(), days: 23.9, other: other))
        XCTAssertTrue(may(FeedbackPromptState(), days: 24, other: other))
    }

    func testGitHubFallbackStaysShortForHebrewAndEmoji() {
        let app = FeedbackApp(name: "NtfyBar", slug: "ntfybar", repo: "roypadina/NtfyBar")
        let url = FeedbackClient.githubURL(app, kind: .bug, title: "באג", details: String(repeating: "התראה 🔔 ", count: 600), diagnostics: ["v1"])
        XCTAssertLessThanOrEqual(url.absoluteString.utf8.count, 6000)
        XCTAssertTrue(url.absoluteString.contains("what-happened="))
    }

    func testGitHubFallbackPrefillsTheTemplateField() {
        let app = FeedbackApp(name: "NtfyBar", slug: "ntfybar", repo: "roypadina/NtfyBar")
        let url = FeedbackClient.githubURL(app, kind: .feature, title: "Zoom & Meet", details: "x", diagnostics: ["v1"])
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "template" }?.value, "feature_request.yml")
        XCTAssertEqual(items.first { $0.name == "title" }?.value, "Zoom & Meet")
        XCTAssertEqual(items.first { $0.name == "problem" }?.value, "x\n\nv1")
    }
}

@MainActor
final class UsageDataTests: XCTestCase {
    func testWelcomeHoldsUsageChecksAndKeepsOptOut() {
        let defaults = UserDefaults.standard
        let keys = ["usageDataEnabled", "usageDataInstallID", "usageDataCounts", "usageDataSentDay",
                    "usageDataLastReport", "usageDataRunning", "usageDataFirstSeen"]
        let saved = keys.map { defaults.object(forKey: $0) }
        let endpoint = UsageData.endpoint
        let blocked = UsageData.blocked
        defer {
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
            UsageData.endpoint = endpoint
            UsageData.blocked = blocked
        }
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        UsageData.endpoint = { "http://127.0.0.1:8787" }
        UsageData.blocked = false
        UsageData.enabled = true
        for key in keys.dropFirst() { defaults.removeObject(forKey: key) }
        let now = Date()

        // With no first-seen date, an eligible check starts the grace period and cannot send.
        UsageData.holdUntilClosed(window)
        XCTAssertTrue(UsageData.awaitingWelcome)
        UsageData.sendIfDue(installDate: nil, settings: [:], now: now)
        XCTAssertNil(defaults.object(forKey: "usageDataFirstSeen"))
        window.close()
        XCTAssertFalse(UsageData.awaitingWelcome)
        UsageData.sendIfDue(installDate: nil, settings: [:], now: now)
        XCTAssertEqual(defaults.object(forKey: "usageDataFirstSeen") as? Date, now)

        UsageData.holdUntilClosed(window)
        UsageData.enabled = false
        window.close()
        XCTAssertFalse(UsageData.enabled)
        defaults.removeObject(forKey: "usageDataFirstSeen")
        UsageData.sendIfDue(installDate: nil, settings: [:], now: now)
        XCTAssertNil(defaults.object(forKey: "usageDataFirstSeen"))
    }

    func testNeverSendsOrCountsUnderXCTest() {
        XCTAssertTrue(UsageData.blocked)
    }

    /// The report is the whole list of what is ever sent: this pins its keys and the settings snapshot's keys and values.
    func testReportHoldsOnlyTheDocumentedKeys() throws {
        var c = Config()
        c.servers = [ServerConfig(url: "https://ntfy.example.org", auth: .token("tk_secret"))]
        var topic = TopicConfig(serverId: c.servers[0].id, topic: "secret-topic-name", label: "Private Builds")
        topic.command = CommandSettings(command: "say hi")
        topic.runLatestHotkey = "ctrl+opt+cmd+l"
        c.commands.allowProtected = true
        topic.commandsReadFor = c.commandIdentity(for: topic)
        c.topics = [topic]
        let settings = UsageSettings.snapshot(config: c, rules: 2, plugins: 1, openAtLogin: true, notificationsAllowed: true)
        let report = UsageData.report(installDate: Date(timeIntervalSinceNow: -10 * 86400), settings: settings,
                                      counts: ["alerts": 3], now: Date())
        XCTAssertEqual(Set(report.keys), ["app", "install", "day", "version", "build", "os", "arch", "lang",
                                          "installAge", "settings", "counts", "otherApps"])
        XCTAssertEqual(Set(settings.keys), ["topics", "topicsOn", "servers", "selfHosted", "serverAuth", "topicCommands", "hotkeys",
                                            "clipboardCopy", "attachments", "catchUp", "rules", "plugins", "quietHours", "quietMax",
                                            "paused", "bellOpens", "topicsMuted", "panelTopicsHidden", "downloadFolderCustom", "groupAlwaysExpanded", "launchAtLogin", "notifications",
                                            "styleLow", "styleDefault", "styleHigh", "styleUrgent", "rulesOn", "plansCustom",
                                            "plansImportant", "popups", "topicsSilent", "sounds", "stickyPopups", "popupOverFull",
                                            "popupTopRight", "popupButtonsOff", "pluginCard", "copyAttachment", "cmdFailAlertOff",
                                            "cmdTimeout", "latestCommand", "hotkeyCopy", "hotkeyRun", "hotkeySend", "retentionCustom",
                                            "quietHoursTimes", "publishCustom", "pluginsOff", "pluginMarkets", "pluginFolders",
                                            "commandsProtected", "commandsRead", "commandsSend"])
        XCTAssertEqual(settings["selfHosted"], "true")
        XCTAssertEqual(settings["commandsProtected"], "yes")
        XCTAssertEqual(settings["commandsRead"], "yes")
        XCTAssertEqual(settings["commandsSend"], "no")
        XCTAssertEqual(settings["serverAuth"], "true")
        XCTAssertEqual(settings["topicCommands"], "true")
        XCTAssertEqual(settings["hotkeys"], "1-2")
        XCTAssertEqual(report["installAge"] as? String, "8-30")
        let text = String(data: try JSONSerialization.data(withJSONObject: report), encoding: .utf8)!
        for secret in ["secret-topic-name", "Private", "example.org", "tk_secret", "say hi", "ctrl+opt"] {
            XCTAssertFalse(text.contains(secret), secret)
        }
        XCTAssertTrue(settings.values.allSatisfy { $0.count <= 12 }, "settings carry enums/bools/buckets only")
    }

    func testPublicServerIsNotSelfHosted() {
        let s = UsageSettings.snapshot(config: Config(), rules: 0, plugins: 0, openAtLogin: false, notificationsAllowed: false)
        XCTAssertEqual(s["selfHosted"], "false")
        XCTAssertEqual(s["topics"], "0")
    }

    func testBuckets() {
        XCTAssertEqual(UsageData.bucket(0), "0")
        XCTAssertEqual(UsageData.bucket(4), "3-5")
        XCTAssertEqual(UsageData.bucket(50), "11+")
    }
}

final class SupportMomentTests: XCTestCase {
    private func msg(priority: Int, sentAgo: TimeInterval) -> Message {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let n = NtfyMessage(id: "m", time: Int64(now.timeIntervalSince1970 - sentAgo), topic: "t", message: "x", priority: priority)
        return Message(topicId: UUID(), ntfy: n, receivedAt: now, isCatchUp: false, raw: "{}")
    }

    @MainActor func test_onlyFreshNormalMessagesAreAMoment() {
        XCTAssertTrue(SupportPrompt.isMoment(msg(priority: 3, sentAgo: 2)))
        XCTAssertFalse(SupportPrompt.isMoment(msg(priority: 4, sentAgo: 2)))
        XCTAssertFalse(SupportPrompt.isMoment(msg(priority: 3, sentAgo: 240)))  // late, handled live after a reconnect
    }

    @MainActor func test_serverErrorBlocksTheCard() {
        XCTAssertFalse(SupportPrompt.serverError([NtfyStream.State.connected, .reconnecting(at: Date())]))
        XCTAssertTrue(SupportPrompt.serverError([NtfyStream.State.connected, .authFailed(status: 401)]))
        XCTAssertTrue(SupportPrompt.serverError([NtfyStream.State.redirected(status: 301)]))
    }
}


@MainActor
final class UsageSwitchShownTests: XCTestCase {
    func testNothingIsSentBeforeWelcomeWasShown() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "usage-switch-shown-test"))
        defer { defaults.removePersistentDomain(forName: "usage-switch-shown-test") }
        XCTAssertFalse(AppModel.usageSwitchWasShown(defaults))
        defaults.set(true, forKey: "didShowWelcome")
        XCTAssertTrue(AppModel.usageSwitchWasShown(defaults))
    }
}

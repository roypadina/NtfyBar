import AppKit
import NtfyBarCore
import ServiceManagement
import UserNotifications

// The per-app side of the feedback kit (FeedbackKit / FeedbackCard / UsageData are copied as is from MeetAlert):
// the feedback card's saved state, the usage-data snapshot, and the start-up wiring.

/// The feedback card's ask bookkeeping. state.json belongs to Core, which can't see the kit's type, so it lives in
/// UserDefaults as JSON (a missing or broken value reads as a fresh state).
@MainActor
enum FeedbackPromptStore {
    private static let key = "feedbackPromptState"

    static var state: FeedbackPromptState {
        get {
            UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(FeedbackPromptState.self, from: $0) }
                ?? FeedbackPromptState()
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }
}

/// The settings snapshot of the daily usage report: booleans, enums and count ranges only. Never a topic, a server
/// address, a label, a rule, a plugin name or a message. Pure, so tests can pin every key.
enum UsageSettings {
    static func snapshot(config c: Config, rules: Int, plugins: Int, openAtLogin: Bool, notificationsAllowed: Bool,
                         rulesOn: Int = 0, now: Date = Date()) -> [String: String] {
        let hotkeys = c.topics.reduce(0) { n, t in n + HotkeyAction.allCases.filter { t.hotkey($0) != nil }.count }
        var out: [String: String] = [
            "topics": UsageData.bucket(c.topics.count),
            "topicsOn": UsageData.bucket(c.topics.filter(\.enabled).count),
            "servers": UsageData.bucket(c.servers.count),
            "selfHosted": String(c.servers.contains { URLComponents(string: $0.url)?.host?.lowercased() != "ntfy.sh" }),
            "serverAuth": String(c.servers.contains { $0.auth != .none }),
            "topicCommands": String(c.topics.contains { $0.command != nil }),
            "hotkeys": UsageData.bucket(hotkeys),
            "clipboardCopy": String(c.topics.contains(where: \.copyToClipboard)),
            "attachments": String(c.topics.contains(where: \.downloadAttachments)),
            "catchUp": String(c.topics.contains(where: \.processMissed)),
            "rules": UsageData.bucket(rules),
            "plugins": UsageData.bucket(plugins),
            "quietHours": String(c.quietHours.enabled),
            "quietMax": String(c.quietHours.maxPriority),
            "paused": String(c.isPaused(at: now)),
            "bellOpens": c.bellOpens.rawValue,
            "topicsMuted": String(c.topics.contains { $0.isMuted(at: now) }),
            "panelTopicsHidden": String(c.topics.contains { !$0.inPanel }),
            "groupAlwaysExpanded": String(c.groupRows == .alwaysExpanded),
            "launchAtLogin": String(openAtLogin),
            "notifications": String(notificationsAllowed),
            "rulesOn": UsageData.bucket(rulesOn),
            "plansCustom": String(c.topics.contains { $0.planShape == .custom }),
            "plansImportant": String(c.topics.contains { if case .important = $0.planShape { true } else { false } }),
            "popups": String(c.topics.contains(where: \.popsUpSomewhere)),
            "topicsSilent": String(c.topics.contains { !$0.notifiesSomewhere && !$0.popsUpSomewhere }),
            "sounds": String(c.topics.contains { $0.alerts.values.contains { $0.sound != nil } }),
            "stickyPopups": String(c.topics.contains { $0.alerts.values.contains { $0.showsPopup && $0.timeoutSec == 0 } }),
            "popupOverFull": String(c.topics.contains { $0.popup.level == .overFullScreen }),
            "popupTopRight": String(c.topics.contains { $0.popup.position == .topRight }),
            "popupButtonsOff": String(c.topics.contains { !$0.popup.showCopy || !$0.popup.showOpen }),
            "pluginCard": String(c.topics.contains { $0.popup.card != nil }),
            "copyAttachment": String(c.topics.contains(where: \.copyAttachment)),
            "cmdFailAlertOff": String(c.topics.contains { $0.command?.notifyOnFailure == false }),
            "cmdTimeout": c.topics.contains { ($0.command?.timeoutSec ?? 30) != 30 } ? "custom" : "default",
            "latestCommand": String(c.topics.contains { !($0.runLatestCommand ?? "").isEmpty }),
            "hotkeyCopy": String(c.topics.contains { $0.hotkey(.copyLatest) != nil }),
            "hotkeyRun": String(c.topics.contains { $0.hotkey(.runLatest) != nil }),
            "hotkeySend": String(c.topics.contains { $0.hotkey(.sendClipboard) != nil }),
            "retentionCustom": String(c.topics.contains { $0.retention != Retention() }),
            "quietHoursTimes": c.quietHours.start == "20:00" && c.quietHours.end == "09:00" ? "default" : "custom",
            "commandsProtected": c.commands.allowProtected ? "yes" : "no",
            "commandsRead": c.topics.contains(where: c.commandsMayRead) ? "yes" : "no",
            "commandsSend": c.topics.contains(where: c.commandsMaySend) ? "yes" : "no",
            "publishCustom": String(c.publish.deviceTag != "ntfybar-mac" || c.publish.title != PublishSettings.computerName),
            "downloadFolderCustom": String(c.downloadDir != nil),
            "pluginsOff": UsageData.bucket(c.plugins.disabledIds.count),
            "pluginMarkets": String(c.plugins.marketplaces != [PluginSettings.officialMarketplace]),
            "pluginFolders": UsageData.bucket(c.plugins.localFolders.count),
        ]
        for u in PopupUrgency.allCases { out["style" + u.rawValue.prefix(1).uppercased() + u.rawValue.dropFirst()] = c.alertStyle(for: u).rawValue }
        return out
    }
}

enum FeedbackDiagnostics {
    static func lines(authorization: UNAuthorizationStatus, topics: Int, enabled: Int, paused: Bool, preview: Bool) -> [String] {
        let allowed = authorization == .authorized || authorization == .provisional
        if preview {
            let notifications = authorization == .notDetermined ? localized("macOS notifications: not asked")
                : allowed ? localized("macOS notifications: allowed") : localized("macOS notifications: denied")
            return [notifications, localized("Topics: \(topics) (\(enabled) on)"),
                    paused ? localized("Paused: yes") : localized("Paused: no")]
        }
        return ["macOS notifications: \(authorization == .notDetermined ? "not asked" : allowed ? "allowed" : "denied")",
                "Topics: \(topics) (\(enabled) on)", "Paused: \(paused ? "yes" : "no")"]
    }
}

@MainActor
extension AppModel {
    var feedbackApp: FeedbackApp {
        let diagnostics = { [engine, notifier] (preview: Bool) in
            FeedbackDiagnostics.lines(authorization: notifier.authorization, topics: engine.config.topics.count,
                                      enabled: engine.config.topics.filter(\.enabled).count,
                                      paused: engine.config.isPaused(at: Date()), preview: preview)
        }
        return FeedbackApp(
            name: "NtfyBar", slug: "ntfybar", repo: "roypadina/NtfyBar",
            diagnostics: { diagnostics(false) },
            present: { AccessoryWindows.shared.show($0) },
            supporterNote: localized("Tipped on Ko-fi? Add your Ko-fi name and your request goes to the front of my queue."),
            onBugSent: { [support] in support.recordBugSent() },
            previewDiagnostics: { diagnostics(true) })
    }

    /// Called from `start()`: menu items and the card use `FeedbackWindow.app`; the usage report goes out at most once a day.
    func startFeedback() {
        FeedbackWindow.app = feedbackApp
        UsageData.slug = "ntfybar"
        UsageData.endpoint = { FeedbackWindow.app.endpoint }
        if isTestMode { UsageData.blocked = true }
        UsageData.start()
        // Not at once: macOS notification permission is still being read, and the first report would say "off".
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { MainActor.assumeIsolated { AppModel.shared.sendUsageIfDue() } }
        // No tick in NtfyBar: an hourly check (and one on wake) is enough for a once-a-day report.
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in MainActor.assumeIsolated { AppModel.shared.sendUsageIfDue() } }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AppModel.shared.sendUsageIfDue() }
        }
    }

    /// `ntfybar send` starts the app without Welcome, and topics can come by command: only Welcome puts the switch on screen.
    static func usageSwitchWasShown(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: "didShowWelcome") }

    func sendUsageIfDue() {
        guard UsageData.active else { return }  // off, test run or no relay: don't even build the snapshot
        guard Self.usageSwitchWasShown(UserDefaults.standard) else { return }
        let auth = notifier.authorization
        UsageData.sendIfDue(installDate: engine.supportPrompt.installDate,
                            settings: UsageSettings.snapshot(
                                config: engine.config, rules: engine.rules.rules.count,
                                plugins: engine.pluginPackages.filter { $0.state == .active }.count,
                                openAtLogin: SMAppService.mainApp.status == .enabled,
                                notificationsAllowed: auth == .authorized || auth == .provisional,
                                rulesOn: engine.rules.rules.filter(\.enabled).count))
    }
}

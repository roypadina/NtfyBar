import AppKit
import NtfyBarCore

/// App-wide wiring: the Core engine plus everything that needs AppKit. One shared instance,
/// created on first use and started by the app delegate.
@MainActor
final class AppModel {
    static let shared = AppModel()

    let engine: Engine
    let notices: OwnNoticeList
    let notifier = Notifier()
    let support: SupportPrompt  // the Ko-fi card's timing (SupportPrompt.swift)
    let hotkeys = GlobalHotkeys()
    let undo = UndoOffer()
    let agentCopy = AgentCopyNotice()
    let settingsEdits = SettingsEdits()
    lazy var publishDraft = PublishDraft(title: engine.config.publish.title)
    private(set) lazy var performer = EffectPerformer(model: self)
    let isTestMode = ProcessInfo.processInfo.environment["NTFYBAR_TEST"] == "1"
    private var started = false
    private var resumeTask: Task<Void, Never>?

    private convenience init() {
        do {
            let version = CommandLineClient.version
            self.init(engine: try Engine(bundledPlugins: Bundle.main.resourceURL?.appendingPathComponent("BundledPlugins"), appVersion: version))
        } catch {
            let alert = NSAlert()
            alert.messageText = localized("NtfyBar can't open its data folder")
            alert.informativeText = error.localizedDescription
            alert.runModal()
            exit(1)
        }
    }

    /// Tests bring their own engine.
    init(engine: Engine) {
        self.engine = engine
        notices = OwnNoticeList(history: engine.ownNotices)
        support = SupportPrompt(engine: engine)
        notifier.model = self
        engine.onHistoryCleared = { [weak undo] in undo?.cancel() }
        engine.onServerRefusal = { [weak self] in self?.postServerRefusal($0) }
    }

    func start() {
        guard !started else { return }
        started = true
        notifier.setUp(model: self)
        engine.onEffects = { [weak self] in self?.performer.perform($0) }
        engine.onCopy = { [weak self] in self?.performer.copy($0) }
        engine.onOpen = { [weak self] in self?.performer.open($0.absoluteString) }
        hotkeys.onPress = { [weak self] in self?.hotkeyPressed($0) }
        applied = (engine.config.topics, engine.config.pausedUntil)
        hotkeys.apply(engine.config)  // later changes: configChanged
        engine.start()
        postHistoryNotices(migration: engine.migrationNotes, newHistory: newHistoryNote)
        engine.startNetworkMonitoring()
        engine.startWatchingFiles()
        scheduleResume()
        support.start()
        startFeedback()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.engine.reconnectAll() }
        }
    }

    static func migrationNotice(_ notes: [String]) -> NotificationText? {
        guard !notes.isEmpty else { return nil }
        let n = notes.filter { $0.hasPrefix("absorbed rule") }.count  // one such note per absorbed rule
        return NotificationText(title: n == 1 ? localized("NtfyBar 1.4: 1 rule became topic plans") : localized("NtfyBar 1.4: \(n) rules became topic plans"),
                                body: localized("Backups: config.pre-1.4.json, rules.pre-1.4.json"))
    }

    /// This run started a new history. The History window says it too: notifications may be off.
    var newHistoryNote: NotificationText? {
        engine.damagedHistory.map {
            NotificationText(title: localized("NtfyBar started a new message history"),
                             body: localized("The old file is damaged. It is kept as \($0.lastPathComponent) in NtfyBar's folder."))
        }
    }

    /// What the shortcuts and the pause timer were last set from.
    private var applied: (topics: [TopicConfig], pausedUntil: Date?) = ([], nil)

    /// Settings, a reload or an external edit changed the config (`StatusItem` watches it).
    func configChanged() {
        let config = engine.config
        if config.pausedUntil != applied.pausedUntil { scheduleResume() }
        if config.topics != applied.topics { hotkeys.apply(config) }
        applied = (config.topics, config.pausedUntil)
    }

    func pause(until date: Date?) {
        try? engine.update { $0.pausedUntil = date }
        scheduleResume()
    }

    /// A timed pause ends without a state change; clear it then, so the status icon (which watches the config) goes back to the bell.
    /// Called on every change of `pausedUntil` (menu, reload, external edit). The config file stores whole seconds, so the
    /// check is "expired", not "unchanged", and the extra second covers that rounding.
    func scheduleResume() {
        resumeTask?.cancel()
        guard let until = engine.config.pausedUntil, until != .distantFuture, until > Date() else { return }
        resumeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(until.timeIntervalSinceNow + 1))
            guard !Task.isCancelled, let self else { return }
            self.engine.reloadIfChangedOnDisk()  // don't overwrite an external edit the 2 s poll hasn't read yet
            guard let p = self.engine.config.pausedUntil, p != .distantFuture, p <= Date() else { return }
            try? self.engine.update { $0.pausedUntil = nil }
        }
    }

    // MARK: global shortcuts

    private var runningLatest: Set<UUID> = []

    /// A topic's global shortcut: copy its newest message, run its command on it and copy the output,
    /// or send the clipboard to it.
    func hotkeyPressed(_ slot: HotkeySlot) {
        guard let topic = engine.config.topic(slot.topicId) else { return }
        UsageData.count("hotkeys")
        if slot.action == .sendClipboard { return sendClipboard(to: topic) }
        let latest = engine.history.recent(topicId: topic.id, limit: 1).first
        if slot.action == .copyLatest { return finish(HotkeyAction.copyOutcome(latest, label: topic.localizedLabel), message: latest) }
        guard let m = latest else { return finish(HotkeyAction.copyOutcome(nil, label: topic.localizedLabel)) }  // "No messages yet"
        guard runningLatest.insert(topic.id).inserted else { return }  // still running from the last press
        let settings = CommandSettings(command: topic.runLatestCommand ?? "", timeoutSec: 60)
        engine.performPending { [self] in
            let result = await CommandRunner.run(settings, message: m, topic: topic)
            runningLatest.remove(topic.id)
            finish(HotkeyAction.commandOutcome(result))
        }
    }

    private func finish(_ outcome: HotkeyAction.Outcome, message: Message? = nil) {
        if let text = outcome.copy { performer.copy(text, for: message) }
        notifier.post(NotificationText(title: outcome.feedback, body: ""), category: nil)
    }

    func label(for topicId: UUID) -> String {
        engine.config.topic(topicId)?.localizedLabel ?? localized("Removed topic")
    }

    /// "label · title" for menus; never the raw topic.
    func recentTitle(_ m: Message) -> String {
        let text = (m.displayTitle(senderName: engine.config.publish.title)
                    ?? (m.body.isEmpty ? m.ntfy.attachment?.name ?? "" : m.body)).replacingOccurrences(of: "\n", with: " ")
        let short = text.count > 60 ? String(text.prefix(57)) + "…" : text
        let label = label(for: m.topicId)
        return m.sent ? localized("Sent · \(label) · \(short)") : "\(label) · \(short)"
    }

    func record(_ what: NoticeStep.What, who: NoticeStep.Who = .you, code: String? = nil, for m: Message) {
        engine.record(NoticeStep(what: what, who: who, code: code), topicId: m.topicId, id: m.ntfy.id)
    }

    func showRecent(_ m: Message, recordRead: Bool = false) {
        if recordRead { setRead(m, true) } else { engine.markRead(m) }
        performer.showPopup(request(for: m), playSound: false, reopening: true)
    }

    /// `m` as its topic's popup shows it.
    func request(for m: Message) -> PopupRequest {
        let settings = engine.config.topic(m.topicId).map { $0.popup.settings(timeoutSec: $0.band(m.priority).timeoutSec) } ?? PopupSettings()
        return PopupRequest(message: m, label: label(for: m.topicId), settings: settings)
    }

    /// A quit before the start got this far must not replace the drafts on disk by nothing.
    private(set) var hasReadDrafts = false

    func saveDrafts() {
        guard hasReadDrafts else { return }
        var drafts = Drafts()
        drafts.publish = publishDraft.stored
        settingsEdits.saveDrafts(into: &drafts, config: engine.config, rules: engine.rules.rules)
        try? engine.store.saveDrafts(drafts)
    }

    func restoreDrafts() {
        hasReadDrafts = true
        guard let drafts = engine.store.takeDrafts() else { return }
        if let publish = drafts.publish { publishDraft.restore(publish) }
        settingsEdits.restoreDrafts(drafts, config: engine.config, rules: engine.rules.rules)
        // Left by 1.16.3, which didn't store the choices: without one, nothing more than the text is sent.
        if let old = drafts.report, FeedbackDraft.stored == nil {
            FeedbackDraft.stored = .init(title: old.title, details: old.details, includeDiagnostics: false, includeLog: false)
        }
    }

    // MARK: publish

    /// The topic of the last send, while it exists and is enabled.
    var lastPublishTopic: TopicConfig? {
        engine.config.publish.lastTopicId.flatMap { engine.config.topic($0) }.flatMap { $0.enabled ? $0 : nil }
    }

    func receiveFinderFiles(_ files: [URL],
                            show: @MainActor (AppModel, [URL], Bool) -> Void = { PublishWindow.show(model: $0, files: $1, skippedFolders: $2) }) {
        let attachments = files.filter { url in
            var directory = ObjCBool(false)
            return !FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) || !directory.boolValue
        }
        let skippedFolders = attachments.count != files.count
        guard !attachments.isEmpty else {
            if skippedFolders { notifier.post(NotificationText(title: PublishDraft.folderNotice, body: ""), category: nil) }
            return
        }
        show(self, attachments, skippedFolders)
    }

    /// Files on the pasteboard (one message each), else a picture as PNG, else text.
    static func clipboardItems(_ pb: NSPasteboard = .general) -> [Outgoing] {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls.map(Outgoing.file)
        }
        if let png = pb.data(forType: .png)
            ?? pb.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) {
            return [.image(png)]
        }
        if let text = pb.string(forType: .string), !text.isEmpty { return [.text(text)] }
        return []
    }

    /// A topic's Send clipboard shortcut.
    func sendClipboard(to topic: TopicConfig) {
        let items = Self.clipboardItems()
        guard !items.isEmpty else {
            notifier.post(NotificationText(title: localized("Couldn't send: the clipboard is empty"), body: ""), category: nil)
            return
        }
        engine.performPending { [self] in
            let result = await send(items, topicId: topic.id, title: engine.config.publish.title, tags: [], priority: 3)
            notifier.post(NotificationText(title: result.text, body: ""), category: nil)
        }
    }

    /// A user-initiated send, described for a notification or the window's status line:
    /// "Sent to “Clipboard” · 2 files" or "Couldn't send: <reason>".
    func send(_ items: [Outgoing], topicId: UUID, title: String, tags: [String], priority: Int,
              excludingDataFiles: Bool = false, onSent: @MainActor @Sendable (Int) -> Void = { _ in }) async -> (ok: Bool, text: String, sent: Int) {
        let result: (ok: Bool, text: String, sent: Int)
        do {
            let sent = try await engine.send(items, topicId: topicId, title: title, tags: tags, priority: priority,
                                             excludingDataFiles: excludingDataFiles, onSent: onSent)
            let files = items.filter { if case .text = $0 { false } else { true } }.count
            let label = label(for: topicId)
            let text = switch files {
            case 0: localized("Sent to “\(label)”")
            case 1: localized("Sent to “\(label)” · 1 file")
            default: localized("Sent to “\(label)” · \(files) files")
            }
            result = (true, text, sent)
        } catch PublishError.partial(let sent, let total, let cause) {
            result = (false, localized("Sent \(sent) of \(total) messages before the send failed (\(cause.reason))."), sent)
        } catch {
            let publishError = error as? PublishError
            result = (false, localized("Couldn't send: \(publishError?.reason ?? error.localizedDescription)"), 0)
        }
        if result.ok { UsageData.count("published") }
        if isTestMode { print("publish \(result.text)"); fflush(stdout) }
        return result
    }

    /// "Edit rules file…": write the current rules first so there is always a file to edit.
    func openRulesFile() {
        if !FileManager.default.fileExists(atPath: engine.store.rulesURL.path) {
            try? engine.store.saveRules(engine.rules)
        }
        NSWorkspace.shared.open(engine.store.rulesURL)
    }

    /// A plugin popup button: the plugin answers with close or a new popup (same panel).
    func pluginPopupAction(_ buttonId: String, markID: String, state: PopupState, onHandled: () -> Void) {
        let c = state.content
        func recordStep(_ what: NoticeStep.What, who: NoticeStep.Who, code: String? = nil) {
            if let topic = c.topicId, let id = c.messageId {
                engine.record(NoticeStep(what: what, who: who, code: code), topicId: topic, id: id)
            }
        }
        guard let ref = c.plugin else { PopupPanel.dismiss(state); return }
        switch engine.pluginPopupAction(ref, buttonId: buttonId, topicId: c.topicId, messageId: c.messageId) {
        case .failed:
            recordStep(.joined, who: .app, code: "buttonFailed")
            state.failed = markID
        case .stale:
            recordStep(.closed, who: .app)
            PopupPanel.dismiss(state)
        case .close:
            recordStep(.acted, who: .you, code: "button")
            onHandled()
            PopupPanel.dismiss(state)
        case let .replace(spec):
            guard let topicId = c.topicId, let messageId = c.messageId else { PopupPanel.dismiss(state); return }
            recordStep(.acted, who: .you, code: "button")
            onHandled()
            state.failed = nil
            let req = PluginPopupRequest(pluginId: ref.pluginId, source: ref.source, pluginName: engine.pluginName(ref.pluginId), spec: spec,
                                         topicId: topicId, messageId: messageId, label: label(for: topicId),
                                         defaults: engine.config.topic(topicId)?.popup.settings(timeoutSec: 0) ?? PopupSettings())
            var next = req.content
            next.key = c.key
            state.content = next
            PopupPanel.relayout()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var activity: NSObjectProtocol?
    private var sendPort: SendPort?
    private var waitingToTerminate = false
    private var commandHost: CommandLineHost?

    private func reply(_ app: NSApplication) {
        guard waitingToTerminate else { return }
        waitingToTerminate = false
        AppModel.shared.performer.flushFileNotices()
        AppModel.shared.saveDrafts()
        app.reply(toApplicationShouldTerminate: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if waitingToTerminate { return .terminateLater }
        commandHost = nil
        let model = AppModel.shared
        let engine = model.engine
        model.saveDrafts()
        guard engine.beginTermination() else {
            model.performer.flushFileNotices()
            model.saveDrafts()
            return .terminateNow
        }
        waitingToTerminate = true
        // A quit that starts inside a main-queue block keeps every main-actor task waiting; a run loop timer still fires.
        let fallback = Timer(timeInterval: 10, repeats: false) { _ in
            MainActor.assumeIsolated {
                engine.endPendingDownloads()
                engine.saveWaitingCommands()
                self.reply(sender)
            }
        }
        RunLoop.main.add(fallback, forMode: .common)
        Task {
            await engine.finishTermination()
            fallback.invalidate()
            reply(sender)
        }
        return .terminateLater
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let environment = ProcessInfo.processInfo.environment
        let name = SendPort.name(environment: environment.filter { $0.key == "NTFYBAR_CONFIG_DIR" })
        sendPort = SendPort(name: name, ready: { [weak self] in self?.commandHost != nil && self?.waitingToTerminate == false }) { [weak self] command, input, expires in
            guard let host = self?.commandHost else {
                return SendPort.failure("busy", "NtfyBar is busy. Try again.", json: command.json)
            }
            return await host.run(command, input: input, expires: expires)
        }
        if sendPort == nil {
            Log.app.error("Couldn't register the command line port.")
            if SendPort.isRegistered(name) { exit(0) }
        }
        if environment["NTFYBAR_CONFIG_DIR"] == nil {
            let deadline = ProcessInfo.processInfo.systemUptime + 1
            while NSRunningApplication.runningApplications(withBundleIdentifier: id)
                // The list may lag while the main thread waits here, so the process itself is asked too.
                .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && kill($0.processIdentifier, 0) == 0 }) {
                if ProcessInfo.processInfo.systemUptime >= deadline { exit(0) }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }

    /// Opening the app again (Finder, Raycast) while its icon is hidden by the notch or a full menu bar.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { SettingsWindow.show() }
        if !AppModel.shared.isTestMode { GuideLauncher.userOpenedApp() }  // opens what a login launch held back
        return false  // true lets SwiftUI also open its Settings scene, empty (PullPing 0.1.2 gotcha)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let quietLaunch = GuideLauncher.launchedAtLogin  // guide: read while launching (Open at Login = SMAppService)
        // Ran before: Welcome was shown (since 1.5.0) or topics were added (older installs). Read before Welcome writes it.
        let existingInstall = UserDefaults.standard.bool(forKey: "didShowWelcome")
            || MainActor.assumeIsolated { !AppModel.shared.engine.config.topics.isEmpty }
        NSApplication.shared.setActivationPolicy(.accessory)
        ensureEditMenu()
        // Live subscriptions must not be napped.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                         reason: "Live ntfy subscriptions")
        MainActor.assumeIsolated {
            let model = AppModel.shared
            model.restoreDrafts()
            model.start()
            if !model.isTestMode, Bundle.main.bundleIdentifier != nil {
                Updates.notice.observer = { [weak model] in model?.recordUpdateNotice($0, event: $1) }
                _ = Updates.controller
            }
            commandHost = CommandLineHost.live(model)
            if Bundle.main.bundleIdentifier != nil {
                NSApp.servicesProvider = FinderSendService { files in
                    model.receiveFinderFiles(files)
                }
            }
            StatusItem.shared.install(model: model)
            if !model.isTestMode, ProcessInfo.processInfo.environment["NTFYBAR_SEND_LAUNCH"] != "1" {
                WelcomeWindow.showOnce()
                GuideLauncher.start(existingInstall: existingInstall, quietLaunch: quietLaunch)  // waits for Welcome
            }
        }
    }

    /// An accessory app only gets ⌘C/⌘V/⌘X/⌘A in text fields when the main menu has these items.
    private func ensureEditMenu() {
        let main = NSApp.mainMenu ?? NSMenu()
        guard !main.items.contains(where: { $0.submenu?.items.contains { $0.action == #selector(NSText.paste(_:)) } == true }) else { return }
        let edit = NSMenu(title: localized("Edit"))
        edit.addItem(withTitle: localized("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: localized("Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: localized("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: localized("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: localized("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: localized("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let item = NSMenuItem(title: localized("Edit"), action: nil, keyEquivalent: "")
        item.submenu = edit
        main.addItem(item)
        NSApp.mainMenu = main
    }
}

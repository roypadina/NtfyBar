import AppKit
import NtfyBarCore
import SwiftUI

/// Carries out the Dispatcher's effects. Every URL goes through SafeOpen (http/https only).
@MainActor
final class EffectPerformer {
    private unowned let model: AppModel
    lazy var pasteboard: NSPasteboard = .general
    var fetchAttachment: (NtfyAttachment, ServerConfig?, URL) async throws -> URL = { attachment, server, dir in
        try await AttachmentFile.download(attachment, server: server, to: dir)
    }

    private struct FileNotice {
        let message: Message
        let label: String
        let silent: Bool
    }

    private var fileNotices: [String: FileNotice] = [:]
    private var burst = FileBurst()
    private var burstNumber = Int64(Date().timeIntervalSince1970 * 1000)
    private var lastFileNotice: String?

    init(model: AppModel) {
        self.model = model
        PopupPanel.openHistory = { [unowned model] in HistoryWindow.show(model: model) }
        PopupPanel.groupRows = { [unowned model] in model.engine.config.groupRows }
    }

    func perform(_ effects: [Effect]) {
        // When the app plays its own sound (popup/rule), the notification stays silent.
        let ownSound = effects.contains { if case .playSound = $0 { true } else { false } }
        let files = Set(effects.compactMap { if case let .attachment(m, _) = $0 { m.id } else { nil } })
        let labels = Dictionary(effects.compactMap { effect -> (String, String)? in
            if case let .notify(m, label) = effect { return (m.id, label) }
            return nil
        }, uniquingKeysWith: { first, _ in first })
        var notified: Set<String> = [], downloading: Set<String> = []
        // Banners and popups shown, not summaries or flood notices.
        let shown = effects.filter { if case .notify = $0 { true } else if case .popup = $0 { true } else if case .pluginPopup = $0 { true } else { false } }.count
        if shown > 0, model.notifier.sink == nil, model.notifier.requestSink == nil { UsageData.count("alerts", by: shown) }
        for effect in effects {
            if model.isTestMode { print("effect \(Self.describe(effect))"); fflush(stdout) }
            switch effect {
            case let .notify(m, label):
                if !files.contains(m.id), notified.insert(m.id).inserted { model.notifier.post(m, label: label, silent: ownSound) }
            case let .summaryNotification(_, label, count):
                model.notifier.post(NotificationText.catchUp(label: label, count: count), category: Notifier.summaryCategory)
            case let .floodNotification(_, label):
                model.notifier.post(NotificationText.flood(label: label), category: Notifier.summaryCategory)
            case let .popup(request):
                showPopup(request, playSound: false)
            case let .pluginPopup(request):
                let content = request.content
                PopupPanel.show(content, style: style(content), ifUnread: unreadCheck(for: content),
                                canReplay: replayCheck(for: content)) { [weak self] button, state in
                    self?.handle(button, in: state)
                }
            case let .summaryPopup(topicId, label, count):
                showSummaryPopup(topicId: topicId, label: label, count: count)
            case let .copy(text):
                copy(text)
            case let .attachment(m, copyAfterSec):
                if downloading.insert(m.id).inserted {
                    if let label = labels[m.id] { fileNotices[m.id] = FileNotice(message: m, label: label, silent: ownSound) }
                    let started = Date()
                    model.engine.performPending { [self] in
                        await downloadAutomatically(m, copyAfterSec: copyAfterSec, started: started)
                    }
                }
            case let .playSound(name):
                NSSound(named: NSSound.Name(name))?.play()
            case let .openURL(url):
                open(url.absoluteString)
            case let .runCommand(settings, m, label, output):
                model.engine.runCommand(settings, message: m, label: label, output: output, onFailure: { [weak model] reason in
                    guard let model else { return }
                    let topic = model.engine.config.topic(m.topicId)
                    let name = topic?.displayLabel == label ? topic?.localizedLabel ?? label : label
                    model.notifier.post(NotificationText(title: localized("Command failed · \(name)"), subtitle: "", body: reason), category: nil)
                }, onResult: output.map { output in { @MainActor @Sendable [weak self] r in
                    guard let self else { return }
                    let res = output.result(of: r, message: m, label: label)
                    if let text = res.copy, model.engine.claimCopy(for: m) { copy(text) }
                    if let note = res.notification, model.engine.config.topic(m.topicId)?.isMuted(at: Date()) != true {
                        model.notifier.post(m, label: label, silent: false, text: note)
                    }
                } })
            case let .runShortcut(name, m):
                model.engine.runShortcut(name: name, message: m) { [weak model] reason in
                    model?.notifier.post(NotificationText(title: localized("Shortcut failed"), subtitle: "", body: reason), category: nil)
                }
            case let .publish(request):
                model.engine.enqueuePublish(request, rateKey: "rules")
            }
        }
    }

    private func canPostFileNotice(_ m: Message) -> Bool {
        let config = model.engine.config, now = Date()
        return !config.isPaused(at: now) && config.topic(m.topicId)?.isMuted(at: now) != true
    }

    func flushFileNotices() {
        let notices = fileNotices.values.sorted { $0.message.receivedAt < $1.message.receivedAt }
        fileNotices.removeAll()
        for notice in notices where canPostFileNotice(notice.message) {
            model.notifier.post(notice.message, label: notice.label, silent: notice.silent)
        }
    }

    private func downloadAutomatically(_ m: Message, copyAfterSec: Double?, started: Date) async {
        do {
            guard AttachmentFile.autoDownloadAllowed(size: m.ntfy.attachment?.size) else { throw AttachmentFile.DownloadError.tooLarge }
            let file = try await attachmentFile(m)
            var copied = false
            if let gap = copyAfterSec {
                let wait = gap - Date().timeIntervalSince(started)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                if model.engine.claimCopy(for: m) { copied = copyFile(file, type: m.ntfy.attachment?.type) }
            }
            guard let notice = fileNotices.removeValue(forKey: m.id), canPostFileNotice(m) else { return }
            postSavedFile(file, notice: notice, copied: copied)
        } catch {
            Log.app.error("attachment: \(error.localizedDescription, privacy: .public)")
            for state in pictureStates.allObjects where state.content.key == m.id { state.failed = "attach-download" }  // an open popup says it too
            guard let notice = fileNotices.removeValue(forKey: m.id), canPostFileNotice(m) else { return }
            let name = AttachmentFile.sanitizedName(m.ntfy.attachment?.name, fallbackURL: SafeOpen.url(m.ntfy.attachment?.url))
            let reason = Self.downloadReason(error)
            var text = NotificationText.message(m, label: notice.label)
            text.body = [text.body, localized("\(name): \(reason)")].filter { !$0.isEmpty }.joined(separator: "\n")
            model.notifier.post(m, label: notice.label, silent: notice.silent, text: text, attachmentFailure: true)
        }
    }

    private static func downloadReason(_ error: Error) -> String {
        switch error as? AttachmentFile.DownloadError {
        case .http(404), .http(410): localized("attachment expired on the server")
        case .tooLarge: localized("attachment too large, not downloaded")
        case let .http(code) where code == 401 || code == 403: localized("download not allowed (HTTP \(code))")
        default: localized("download failed")
        }
    }

    private func postSavedFile(_ file: URL, notice: FileNotice, copied: Bool) {
        let m = notice.message, count = burst.add(at: Date())
        var text = NotificationText.message(m, label: notice.label)
        let identifier: String
        let replacing: String?
        if count == 1 {
            let name = file.lastPathComponent
            text.body = copied ? localized("\(name) saved and copied") : localized("\(name) saved")
            identifier = "file-\(m.id)"
            replacing = nil
        } else {
            text = NotificationText(title: localized("\(count) files saved"), body: copied ? localized("The last one is on the clipboard.") : "")
            burstNumber += 1
            identifier = "files-\(burstNumber)"
            replacing = lastFileNotice
        }
        lastFileNotice = identifier
        model.notifier.postFile(text, identifier: identifier, message: m, file: file, silent: notice.silent, replacing: replacing)
    }

    func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // Manual copy, outside the popup action handler: no message handling or usage bookkeeping.
    @discardableResult
    func copyForAgent(_ message: Message, label: String) -> Bool {
        guard let prompt = MessageAgentPrompt.make(message, label: label, config: model.engine.config,
                                                  executable: Bundle.main.executableURL?.path ?? "", now: Date()) else { return false }
        pasteboard.clearContents()
        guard pasteboard.setString(prompt, forType: .string) else { return false }
        AccessibilityNotification.Announcement(AgentCopyNotice.copied).post()
        return true
    }

    /// message id -> saved file, so Copy file after Download (or an auto-download) doesn't fetch twice.
    private var savedFiles: [String: URL] = [:]
    private var downloads: [String: Task<URL, Error>] = [:]
    private let pictureStates = NSHashTable<PopupState>.weakObjects()

    func savedFile(id: String) -> URL? {
        guard let url = savedFiles[id], FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func watchPicture(_ state: PopupState) {
        guard state.content.attachment != nil else { return }
        pictureStates.add(state)
        state.picture = savedFile(id: state.content.key).flatMap(PopupPicture.load)
    }

    func recordSavedFile(_ url: URL, for m: Message) {
        savedFiles[m.id] = url
        let states = pictureStates.allObjects.filter { $0.content.key == m.id && $0.content.attachment != nil }
        guard !states.isEmpty, let picture = PopupPicture.load(url) else { return }
        for state in states { state.picture = picture }
        PopupPanel.relayout()
    }

    private func attachmentFile(_ m: Message) async throws -> URL {
        if let file = savedFile(id: m.id) { return file }
        if let task = downloads[m.id] { return try await task.value }
        guard let a = m.ntfy.attachment else { throw AttachmentFile.Failure(errorDescription: "no attachment") }
        let config = model.engine.config
        let server = config.topic(m.topicId).flatMap { config.server($0.serverId) }
        let task = Task { [self] in
            defer { downloads[m.id] = nil }
            let file = try await fetchAttachment(a, server, config.downloadFolder)
            recordSavedFile(file, for: m)
            return file
        }
        downloads[m.id] = task
        return try await task.value
    }

    /// Images paste as a picture anywhere; every other type pastes as a file in Finder.
    @discardableResult
    func copyFile(_ file: URL, type: String?) -> Bool {
        let pb = pasteboard
        pb.clearContents()
        if type?.lowercased().hasPrefix("image/") == true, let tiff = NSImage(contentsOf: file)?.tiffRepresentation {
            let item = NSPasteboardItem()
            item.setData(tiff, forType: .tiff)
            if let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) { item.setData(png, forType: .png) }
            return pb.writeObjects([item])
        } else {
            return pb.writeObjects([file as NSURL])
        }
    }

    func openFile(_ file: URL) {
        if AttachmentFile.canOpen(file) { NSWorkspace.shared.open(file) }
        else if FileManager.default.fileExists(atPath: file.path) { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }

    func openFolder(_ folder: URL) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        } catch { Log.app.error("download folder: \(error.localizedDescription, privacy: .public)") }
    }

    func useRecentFile(_ m: Message, copy: Bool) {
        model.engine.performPending { [self] in
            let succeeded: Bool
            do {
                let file = try await attachmentFile(m)
                if copy {
                    succeeded = copyFile(file, type: m.ntfy.attachment?.type)
                } else {
                    openFile(file)
                    model.engine.markRead(m)
                    succeeded = true
                }
            } catch {
                Log.app.error("attachment: \(error.localizedDescription, privacy: .public)")
                succeeded = false
            }
            if !succeeded {
                showPopup(model.request(for: m), playSound: false, failed: copy ? "attach-copy" : "attach-download")
            }
        }
    }

    func open(_ text: String?) {
        guard let url = SafeOpen.url(text) else {
            if text?.isEmpty == false { Log.app.error("refused to open a non-http(s) URL") }
            return
        }
        NSWorkspace.shared.open(url)
    }

    func showPopup(_ request: PopupRequest, playSound: Bool, failed: String? = nil, reopening: Bool = false) {
        let content = PopupContent.forMessage(request)
        if playSound, let sound = request.settings.sound(forPriority: request.message.priority) {
            NSSound(named: NSSound.Name(sound))?.play()
        }
        PopupPanel.show(content, style: style(content), prepare: { [weak self] state in
            self?.watchPicture(state)
            self?.prepareAgentCopy(request, in: state)
            if let failed { state.failed = failed }
        }, ifUnread: unreadCheck(for: content), canReplay: replayCheck(for: content), reopening: reopening) { [weak self] button, state in
            self?.handle(button, in: state)
        }
    }

    func prepareAgentCopy(_ request: PopupRequest, in state: PopupState) {
        guard !request.message.sent else {
            state.copyForAgent = nil
            return
        }
        state.copyForAgent = { [weak self] in self?.copyForAgent(request.message, label: request.label) == true }
    }

    func unreadCheck(for content: PopupContent) -> (() -> Bool)? {
        guard let topic = content.topicId, let id = content.messageId else { return nil }
        return { [weak self] in self?.model.engine.history.message(topicId: topic, id: id)?.read == false }
    }

    func replayCheck(for content: PopupContent) -> (() -> Bool)? {
        guard let topicID = content.topicId else { return nil }
        return { [weak self] in
            guard let config = self?.model.engine.config, let topic = config.topic(topicID) else { return false }
            let now = Date()
            return !config.isPaused(at: now) && !topic.isMuted(at: now)
        }
    }

    /// Resolved once, when the popup opens.
    private func style(_ content: PopupContent) -> AlertStyle { model.engine.config.alertStyle(for: content.urgency) }

    func showSummaryPopup(topicId: UUID, label: String, count: Int) {
        let content = PopupContent.flood(topicId: topicId, label: label, count: count)
        PopupPanel.show(content, style: style(content)) { [weak self] button, state in
            self?.handle(button, in: state)
        }
    }

    /// One handler for every popup button. Opening, http actions and dismissing mark the message read.
    func handle(_ button: PopupContent.Button, in state: PopupState) {
        let content = state.content
        let markRead = { [model] in
            if let topicId = content.topicId, let id = content.messageId,
               let m = model.engine.history.message(topicId: topicId, id: id) {
                model.engine.markRead(m)
            }
        }
        // The Ko-fi card's moment (SupportPrompt.swift): the user handled this message's popup.
        let handled = { [model] (action: Bool) in
            if let topicId = content.topicId, let id = content.messageId,
               let m = model.engine.history.message(topicId: topicId, id: id) {
                model.support.handled(m, action: action)
            }
        }
        switch button.action {
        case let .open(url):
            open(url.absoluteString)
            markRead()
            handled(true)
            PopupPanel.dismiss(state)
        case let .copy(text):
            copy(text)
            handled(true)
            flash(button.id, in: state)
        case let .attachment(copyIt):
            guard let topicId = content.topicId, let id = content.messageId,
                  let m = model.engine.history.message(topicId: topicId, id: id) else { state.failed = button.id; return }
            model.engine.performPending { [self] in
                do {
                    let file = try await attachmentFile(m)
                    if copyIt, !copyFile(file, type: m.ntfy.attachment?.type) { state.failed = button.id; return }
                    state.failed = nil
                    handled(true)
                    flash(button.id, in: state)
                } catch {
                    Log.app.error("attachment: \(error.localizedDescription, privacy: .public)")
                    state.failed = button.id
                }
            }
        case .attachmentFolder:
            handled(true)
            let saved = content.topicId.flatMap { t in content.messageId.flatMap { savedFile(id: "\(t.uuidString)/\($0)") } }
            switch AttachmentFile.folderAction(saved: saved, in: model.engine.config.downloadFolder) {
            case let .reveal(file): NSWorkspace.shared.activateFileViewerSelecting([file])
            case let .openFolder(dir): openFolder(dir)
            }
        case .dismiss:
            markRead()
            // A failed button is not a moment for the Ko-fi card either.
            if PopupPanel.bulkClose || state.failed != nil { model.support.bulkDismissed() } else { handled(false) }
            PopupPanel.dismiss(state)
        case .showHistory:
            HistoryWindow.show(model: model)
            PopupPanel.dismiss(state)
        case let .http(action):
            model.engine.performPending { [self] in
                let ok = await HTTPAction.perform(action, session: Self.actionSession)
                if ok {
                    markRead()
                    handled(true)
                    if button.clears { PopupPanel.dismiss(state) } else { flash(button.id, in: state) }
                } else {
                    state.failed = button.id
                }
            }
        case let .plugin(buttonId):
            model.pluginPopupAction(buttonId, markID: button.id, state: state, onHandled: { handled(true) })
        }
    }

    private func flash(_ id: String, in state: PopupState) {
        state.flashed = id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if state.flashed == id { state.flashed = nil }
        }
    }

    /// ntfy `http` action buttons: no cookies, no cache, never the server's credentials.
    static let actionSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    static func describe(_ e: Effect) -> String {
        switch e {
        case let .notify(m, _): "notify \(m.ntfy.id)"
        case let .popup(r): "popup \(r.message.ntfy.id)"
        case let .pluginPopup(r): "pluginPopup \(r.pluginId)"
        case let .summaryPopup(_, _, n): "summaryPopup \(n)"
        case let .summaryNotification(_, _, n): "summaryNotification \(n)"
        case .floodNotification: "floodNotification"
        case .copy: "copy"
        case .attachment: "attachment"
        case let .playSound(s): "sound \(s)"
        case let .runCommand(_, m, _, _): "command \(m.ntfy.id)"
        case let .runShortcut(name, _): "shortcut \(name)"
        case .openURL: "openURL"
        case .publish: "publish"
        }
    }
}

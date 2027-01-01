import AppKit
import NtfyBarCore
import SwiftUI

/// Carries out the Dispatcher's effects. Every URL goes through SafeOpen (http/https only).
@MainActor
final class EffectPerformer {
    private unowned let model: AppModel
    lazy var pasteboard: NSPasteboard = .general
    var openURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    var revealFile: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    var performHTTP: (NtfyAction) async -> Bool = { await HTTPAction.perform($0, session: actionSession) }
    lazy var showHistory: () -> Void = { [unowned model] in HistoryWindow.show(model: model) }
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
    private var fileBurstID: UUID?
    private var fileBurstTopic: UUID?

    private struct FloodNotice {
        let dispatchID: UUID?
        let entry: NoticeEntry
        var hasShownPopup = false
    }

    private var floods: [UUID: FloodNotice] = [:]

    init(model: AppModel) {
        self.model = model
        PopupPanel.openHistory = { [weak self] in self?.showHistory() }
        PopupPanel.groupRows = { [weak model] in model?.engine.config.groupRows ?? .clickToExpand }
        PopupPanel.onStep = { [weak self] in self?.recordPopupStep($1, for: $0) }
        PopupPanel.onNotBack = { [weak self] in self?.recordNotBack($0) }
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
            case let .summaryNotification(topicId, label, count):
                let title = count == 1 ? "1 message while away" : "\(count) messages while away"
                let notice = ownNotice(kind: "away", title: title, topic: topicId, count: count)
                model.notifier.post(NotificationText.catchUp(label: label, count: count), category: Notifier.summaryCategory, notice: notice)
            case let .floodNotification(topicId, label):
                let flood = floodNotice(topicId)
                model.notifier.post(NotificationText.flood(label: label), category: Notifier.summaryCategory, notice: flood.entry, continuing: true)
            case let .popup(request):
                showPopup(request, playSound: false)
            case let .pluginPopup(request):
                let content = request.content
                PopupPanel.show(content, style: style(content), prepare: { [weak self] in self?.prepareLinks(in: $0) },
                                ifUnread: unreadCheck(for: content), canReplay: replayCheck(for: content)) { [weak self] button, state in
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
            model.record(.joined, who: .app, code: copied ? "savedCopied" : "saved", for: m)
            guard let notice = fileNotices.removeValue(forKey: m.id), canPostFileNotice(m) else { return }
            postSavedFile(file, notice: notice, copied: copied)
        } catch {
            Log.app.error("attachment: \(error.localizedDescription, privacy: .public)")
            model.record(.joined, who: .app, code: "fileFailed", for: m)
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
        var noticeEntry: NoticeEntry?
        if count == 1 {
            (fileBurstID, fileBurstTopic) = (nil, m.topicId)
            let name = file.lastPathComponent
            text.body = copied ? localized("\(name) saved and copied") : localized("\(name) saved")
            identifier = "file-\(m.id)"
            replacing = nil
        } else {
            text = NotificationText(title: localized("\(count) files saved"), body: copied ? localized("The last one is on the clipboard.") : "")
            burstNumber += 1
            identifier = "files-\(burstNumber)"
            replacing = lastFileNotice
            let id = fileBurstID ?? UUID()
            fileBurstID = id
            var entry = ownNotice(id: id, kind: "files", title: "Files saved", topic: m.topicId, message: m.ntfy.id, count: count)
            entry.refs["folder"] = Self.folderRef(file.deletingLastPathComponent())
            if fileBurstTopic != m.topicId { (entry.refs["topic"], entry.place) = (nil, "") }  // files of two topics
            entry.steps = [NoticeStep(what: count == 2 ? .shown : .joined, who: .app, code: count == 2 ? "banner" : "saved")]
            noticeEntry = entry
        }
        lastFileNotice = identifier
        model.notifier.postFile(text, identifier: identifier, message: m, file: file, silent: notice.silent,
                                replacing: replacing, notice: noticeEntry)
    }

    @discardableResult
    func copy(_ text: String, for message: Message? = nil) -> Bool {
        pasteboard.clearContents()
        let copied = pasteboard.setString(text, forType: .string)
        if let message {
            model.record(copied ? .acted : .joined, who: copied ? .you : .app, code: copied ? "copied" : "buttonFailed", for: message)
        }
        return copied
    }

    // Manual copy, outside the popup action handler: no message handling or usage bookkeeping.
    @discardableResult
    func copyForAgent(_ message: Message, label: String) -> Bool {
        guard let prompt = MessageAgentPrompt.make(message, label: label, config: model.engine.config,
                                                  executable: Bundle.main.executableURL?.path ?? "", now: Date()) else { return false }
        pasteboard.clearContents()
        guard pasteboard.setString(prompt, forType: .string) else {
            model.record(.joined, who: .app, code: "buttonFailed", for: message)
            return false
        }
        model.record(.acted, code: "agent", for: message)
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

    @discardableResult
    func openFile(_ file: URL) -> Bool {
        if AttachmentFile.canOpen(file) { return openURL(file) }
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        revealFile(file)
        return true
    }

    @discardableResult
    func openFolder(_ folder: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return openURL(folder)
        } catch {
            Log.app.error("download folder: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func useRecentFile(_ m: Message, copy: Bool) {
        model.engine.performPending { [self] in
            let succeeded: Bool
            var showFailure = true
            do {
                let file = try await attachmentFile(m)
                if copy {
                    succeeded = copyFile(file, type: m.ntfy.attachment?.type)
                } else {
                    succeeded = openFile(file)
                    showFailure = false
                    model.engine.markRead(m)
                }
            } catch {
                Log.app.error("attachment: \(error.localizedDescription, privacy: .public)")
                succeeded = false
            }
            if succeeded {
                model.record(.acted, code: copy ? "fileCopied" : "file", for: m)
            } else {
                model.record(.joined, who: .app, code: "buttonFailed", for: m)
                if showFailure { showPopup(model.request(for: m), playSound: false, failed: copy ? "attach-copy" : "attach-download") }
            }
        }
    }

    @discardableResult
    func open(_ text: String?, for message: Message? = nil) -> Bool {
        let opened: Bool
        if let url = SafeOpen.url(text) {
            opened = openURL(url)
        } else {
            if text?.isEmpty == false { Log.app.error("refused to open a non-http(s) URL") }
            opened = false
        }
        if let message {
            model.record(opened ? .acted : .joined, who: opened ? .you : .app, code: opened ? "opened" : "buttonFailed", for: message)
        }
        return opened
    }

    func showPopup(_ request: PopupRequest, playSound: Bool, failed: String? = nil, reopening: Bool = false, afterSnooze: Bool = false) {
        let content = PopupContent.forMessage(request)
        if playSound, let sound = request.settings.sound(forPriority: request.message.priority) {
            NSSound(named: NSSound.Name(sound))?.play()
        }
        PopupPanel.show(content, style: style(content), prepare: { [weak self] state in
            self?.watchPicture(state)
            self?.prepareLinks(in: state)
            self?.prepareAgentCopy(request, in: state)
            if let failed { state.failed = failed }
        }, ifUnread: unreadCheck(for: content), canReplay: replayCheck(for: content), reopening: reopening,
                        afterSnooze: afterSnooze) { [weak self] button, state in
            self?.handle(button, in: state)
        }
    }

    func prepareLinks(in state: PopupState) {
        state.openLink = { [weak self, weak state] url in
            guard let self, let state else { return }
            let opened = open(url.absoluteString)
            recordMessageStep(NoticeStep(what: opened ? .acted : .joined, who: opened ? .you : .app,
                                         code: opened ? "link" : "buttonFailed"), for: state.content)
        }
    }

    func snooze(_ m: Message, seconds: Int) {
        let engine = model.engine
        guard let stored = engine.history.message(topicId: m.topicId, id: m.ntfy.id),
              !stored.sent, engine.config.topic(stored.topicId) != nil else { return }
        if stored.read { engine.markUnread(stored) }
        let content = PopupContent.forMessage(model.request(for: stored))
        let unread = unreadCheck(for: content), canReplay = replayCheck(for: content)
        PopupPanel.snooze(content, seconds: seconds, ifEligible: { unread?() == true && canReplay?() == true }) { [weak self] in
            guard let self, let fresh = model.engine.history.message(topicId: m.topicId, id: m.ntfy.id) else { return }
            showPopup(model.request(for: fresh), playSound: false, afterSnooze: true)
        }
    }

    private func recordNotBack(_ content: PopupContent) {
        let engine = model.engine, now = Date()
        guard let topicId = content.topicId, let id = content.messageId,
              let topic = engine.config.topic(topicId), engine.history.message(topicId: topicId, id: id)?.read == false else { return }
        let code = topic.isMuted(at: now) ? "muted" : engine.config.isPaused(at: now) ? "paused" : nil
        if let code { recordMessageStep(NoticeStep(what: .notShown, who: .app, code: code), for: content) }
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
        let flood = floodNotice(topicId)
        var content = PopupContent.flood(topicId: topicId, label: label, count: count)
        content.noticeID = flood.entry.id
        PopupPanel.show(content, style: style(content)) { [weak self] button, state in
            self?.handle(button, in: state)
        }
    }

    /// Tells whether a folder is still the one of a notice, without writing its path down.
    static func folderRef(_ folder: URL) -> String { NoticeHistory.id(from: folder.standardizedFileURL.path).uuidString }

    private func ownNotice(id: UUID = UUID(), kind: String, title: String, topic: UUID, message: String? = nil,
                           count: Int? = nil) -> NoticeEntry {
        var refs = ["topic": topic.uuidString]
        if let message { refs["message"] = message }
        if let count { refs["count"] = String(count) }
        return NoticeEntry(id: id, kind: kind, title: title,
                           place: model.engine.config.topic(topic)?.displayLabel ?? "", refs: refs)
    }

    private func floodNotice(_ topicId: UUID) -> FloodNotice {
        let dispatchID = model.engine.dispatcher.floodID(for: topicId)
        if let flood = floods[topicId], flood.dispatchID == dispatchID { return flood }
        let flood = FloodNotice(dispatchID: dispatchID, entry: ownNotice(kind: "flood", title: "Many messages at once", topic: topicId))
        floods[topicId] = flood
        model.engine.ownNotices.begin(flood.entry)
        return flood
    }

    private func recordPopupStep(_ step: NoticeStep, for content: PopupContent) {
        guard let id = content.noticeID else { recordMessageStep(step, for: content); return }
        let history = model.engine.ownNotices
        if step.what == .shown, let topic = content.topicId, var flood = floods[topic], flood.entry.id == id {
            history.step(id, flood.hasShownPopup ? NoticeStep(at: step.at, what: .shownAgain, who: step.who) : step)
            flood.hasShownPopup = true
            floods[topic] = flood
        } else {
            history.step(id, step)
        }
    }

    private func recordMessageStep(_ step: NoticeStep, for content: PopupContent) {
        if let topic = content.topicId, let id = content.messageId { model.engine.record(step, topicId: topic, id: id) }
    }

    /// One handler for every popup button. Opening, http actions and dismissing mark the message read.
    func handle(_ button: PopupContent.Button, in state: PopupState) {
        let content = state.content
        let record = { (what: NoticeStep.What, who: NoticeStep.Who, code: String?) in
            self.recordPopupStep(NoticeStep(what: what, who: who, code: code), for: content)
        }
        let finished = { (ok: Bool, code: String) in
            record(ok ? .acted : .joined, ok ? .you : .app, ok ? code : "buttonFailed")
        }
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
            finished(open(url.absoluteString), "opened")
            markRead()
            handled(true)
            PopupPanel.dismiss(state)
        case let .copy(text):
            finished(copy(text), "copied")
            handled(true)
            flash(button.id, in: state)
        case let .attachment(copyIt):
            guard let topicId = content.topicId, let id = content.messageId,
                  let m = model.engine.history.message(topicId: topicId, id: id) else {
                state.failed = button.id
                finished(false, "file")
                return
            }
            model.engine.performPending { [self] in
                do {
                    let file = try await attachmentFile(m)
                    if copyIt, !copyFile(file, type: m.ntfy.attachment?.type) {
                        state.failed = button.id
                        finished(false, "fileCopied")
                        return
                    }
                    finished(true, copyIt ? "fileCopied" : "file")
                    state.failed = nil
                    handled(true)
                    flash(button.id, in: state)
                } catch {
                    Log.app.error("attachment: \(error.localizedDescription, privacy: .public)")
                    state.failed = button.id
                    finished(false, "file")
                }
            }
        case .attachmentFolder:
            handled(true)
            let saved = content.topicId.flatMap { t in content.messageId.flatMap { savedFile(id: "\(t.uuidString)/\($0)") } }
            switch AttachmentFile.folderAction(saved: saved, in: model.engine.config.downloadFolder) {
            case let .reveal(file): revealFile(file); finished(true, "folder")
            case let .openFolder(dir): finished(openFolder(dir), "folder")
            }
        case .dismiss:
            if !state.isListRow { record(.dismissed, .you, nil) }
            markRead()
            // A failed button is not a moment for the Ko-fi card either.
            if PopupPanel.bulkClose || state.failed != nil { model.support.bulkDismissed() } else { handled(false) }
            PopupPanel.dismiss(state)
        case .showHistory:
            record(.acted, .you, "opened")
            showHistory()
            PopupPanel.dismiss(state)
        case .showPopup:
            if let topic = content.topicId, let id = content.messageId,
               let message = model.engine.history.message(topicId: topic, id: id) { model.showRecent(message) }
        case let .http(action):
            guard !state.isListRow else { return }  // `forList` takes them out; only a pop-up sends them
            model.engine.performPending { [self] in
                let ok = await performHTTP(action)
                finished(ok, "button")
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

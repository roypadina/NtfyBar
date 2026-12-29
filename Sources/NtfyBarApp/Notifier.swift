import AppKit
import NtfyBarCore
import UserNotifications

/// macOS notifications. Only works from a bundled app — `swift run` has no bundle identifier and
/// UNUserNotificationCenter would crash, so everything here is a no-op there.
@MainActor
final class Notifier: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let messageCategory = "ntfybar.message"
    static let summaryCategory = "ntfybar.summary"
    static let fileCategory = "ntfybar.file"
    static let filesCategory = "ntfybar.files"
    static let settingsCategory = "ntfybar.settings"

    @Published private(set) var authorization: UNAuthorizationStatus = .notDetermined
    private weak var model: AppModel?
    /// Tests take what would be posted; nothing then reaches the notification centre.
    var sink: ((NotificationText) -> Void)?
    var requestSink: ((UNNotificationRequest, [UNNotificationAction], String?) -> Void)?

    var isAvailable: Bool { Bundle.main.bundleIdentifier != nil }

    func setUp(model: AppModel) {
        self.model = model
        guard sink == nil, requestSink == nil, isAvailable else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(Set([Self.messageCategory, Self.summaryCategory, Self.fileCategory, Self.filesCategory, Self.settingsCategory].map {
            UNNotificationCategory(identifier: $0, actions: Self.actions($0), intentIdentifiers: [])
        }))
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, error in
            if let error { Log.app.error("notification permission: \(error.localizedDescription, privacy: .public)") }
            Task { @MainActor in self.refreshAuthorization() }
        }
    }

    func refreshAuthorization() {
        guard sink == nil, requestSink == nil, isAvailable else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            Task { @MainActor in
                self.authorization = status
                Log.app.info("notification authorization: \(status.rawValue, privacy: .public)")
            }
        }
    }

    /// `text` replaces the usual title/body (a rule's Run command output); Copy, Open and the click stay the message's.
    func post(_ m: Message, label: String, silent: Bool, text: NotificationText? = nil, attachmentFailure: Bool = false) {
        let output = text != nil && !attachmentFailure
        let text = text ?? NotificationText.message(m, label: label)
        let content = Self.content(text)
        content.categoryIdentifier = Self.messageCategory
        content.threadIdentifier = m.topicId.uuidString
        content.userInfo = ["topicId": m.topicId.uuidString, "id": m.ntfy.id, "output": output]
        // ntfy semantics: min/low priority make no sound.
        content.sound = silent || m.priority <= 2 ? nil : .default
        add(text, identifier: m.id, content: content)
    }

    /// App-level notices (catch-up summary, flood notice, failed command).
    func post(_ text: NotificationText, category: String?) {
        let content = Self.content(text)
        if let category { content.categoryIdentifier = category }
        add(text, identifier: UUID().uuidString, content: content)
    }

    func postFile(_ text: NotificationText, identifier: String, message: Message, file: URL, silent: Bool, replacing: String?) {
        let content = Self.content(text)
        content.categoryIdentifier = replacing == nil ? Self.fileCategory : Self.filesCategory
        content.threadIdentifier = message.topicId.uuidString
        content.userInfo = ["topicId": message.topicId.uuidString, "id": message.ntfy.id, "path": file.path]
        content.sound = silent || message.priority <= 2 || replacing != nil ? nil : .default
        add(text, identifier: identifier, content: content, replacing: replacing)
    }

    private static func content(_ text: NotificationText) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.subtitle = text.subtitle
        content.body = text.body
        return content
    }

    private static func actions(_ category: String) -> [UNNotificationAction] {
        let open = UNNotificationAction(identifier: "open", title: localized("Open"), options: [])
        let folder = UNNotificationAction(identifier: "open-folder", title: localized("Open folder"), options: [])
        switch category {
        case messageCategory: return [UNNotificationAction(identifier: "copy", title: localized("Copy"), options: []), open]
        case fileCategory: return [open, folder]
        case filesCategory: return [folder]
        default: return []
        }
    }

    private func add(_ text: NotificationText, identifier: String, content: UNNotificationContent, replacing: String? = nil) {
        sink?(text)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        if let requestSink { requestSink(request, Self.actions(content.categoryIdentifier), replacing) }
        guard sink == nil, requestSink == nil, isAvailable else { return }
        let center = UNUserNotificationCenter.current()
        if let replacing {
            center.removePendingNotificationRequests(withIdentifiers: [replacing])
            center.removeDeliveredNotifications(withIdentifiers: [replacing])
        }
        center.add(request) { error in
            if let error { Log.app.error("notification failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let category = response.notification.request.content.categoryIdentifier
        let action = response.actionIdentifier
        let topicText = info["topicId"] as? String
        let id = info["id"] as? String
        let output = info["output"] as? Bool ?? false
        let path = info["path"] as? String
        Task { @MainActor in
            self.handle(action: action, category: category, topicId: topicText.flatMap(UUID.init(uuidString:)), id: id,
                        output: output, path: path)
            completionHandler()
        }
    }

    enum FileTarget: Equatable { case file(URL), folder(URL) }

    static func fileTarget(action: String, category: String, path: String?) -> FileTarget? {
        guard category == fileCategory || category == filesCategory,
              let path, path.hasPrefix("/"), !path.contains("\0"), FileManager.default.fileExists(atPath: path) else { return nil }
        let file = URL(fileURLWithPath: path)
        if action == "open-folder" || (category == filesCategory && action == UNNotificationDefaultActionIdentifier) {
            return .folder(file.deletingLastPathComponent())
        }
        if category == fileCategory, action == "open" { return .file(file) }
        return nil
    }

    private func handle(action: String, category: String, topicId: UUID?, id: String?, output: Bool, path: String?) {
        if let pane = Self.settingsPane(for: category) {
            SettingsWindow.show(pane)
            return
        }
        guard let model else { return }
        if category == Self.summaryCategory {
            HistoryWindow.show(model: model)
            return
        }
        switch Self.fileTarget(action: action, category: category, path: path) {
        case let .file(file): model.performer.openFile(file); return
        case let .folder(folder): model.performer.openFolder(folder); return
        case nil:
            if category == Self.filesCategory || (category == Self.fileCategory && action != UNNotificationDefaultActionIdentifier) { return }
        }
        guard let topicId, let id, let m = model.engine.history.message(topicId: topicId, id: id) else { return }
        model.engine.markRead(m)
        if !output { model.support.handled(m, action: true) }
        switch action {
        case "copy":
            model.performer.copy(m.body)
        case "open":
            model.performer.open(m.ntfy.click)
        default:  // clicked the banner itself
            if SafeOpen.url(m.ntfy.click) != nil {
                model.performer.open(m.ntfy.click)
            } else {
                model.showRecent(m)
            }
        }
    }

    static func settingsPane(for category: String) -> SettingsPane? {
        category == settingsCategory ? .servers : nil
    }
}

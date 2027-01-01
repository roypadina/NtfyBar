import Foundation
import NtfyBarCore

extension AppModel {
    func postHistoryNotices(migration: [String], newHistory: NotificationText?) {
        if let note = Self.migrationNotice(migration) {
            notifier.post(note, category: nil, notice: NoticeEntry(kind: "history", title: "NtfyBar 1.4 moved rules into topic plans"))
        }
        if let note = newHistory {
            notifier.post(note, category: nil, notice: NoticeEntry(kind: "history", title: "NtfyBar started a new message history"))
        }
    }

    func postServerRefusal(_ note: NotificationText) {
        notifier.post(note, category: Notifier.settingsCategory, notice: NoticeEntry(kind: "server", title: "NtfyBar can't receive"))
    }

    func recordUpdateNotice(_ version: String, event: UpdateNotice.Event, at date: Date = Date()) {
        // Sparkle supplies the offered version. Keep release notes and all other feed fields out of history.
        let entry = NoticeEntry(id: NoticeHistory.id(from: "update@\(version)"), kind: "update",
                                title: "NtfyBar \(version) is ready")
        let history = engine.ownNotices
        switch event {
        case .shown: history.present(entry, code: "updateShown", at: date)
        case .later(let until):
            history.step(entry.id, NoticeStep(at: date, what: .snoozed, who: .you, code: "updateLater", until: until))
        case .closed:
            history.step(entry.id, NoticeStep(at: date, what: .closed, who: .you, code: "updateClosed"))
        case .openedWhatsNew:
            history.step(entry.id, NoticeStep(at: date, what: .acted, who: .you, code: "updateOpened"))
        }
    }
}

/// Both views read the same snapshot. The history queue does the disk read; only publishing the result runs on the main actor.
@MainActor @Observable
final class OwnNoticeList {
    private(set) var entries: [NoticeEntry] = []
    private let history: NoticeHistory
    private var pending = false
    private var needsReload = false

    init(history: NoticeHistory) {
        self.history = history
        history.onChange = { [weak self] in Task { @MainActor in self?.reload() } }
        reload()
    }

    private func reload() {
        guard !pending else { needsReload = true; return }
        pending = true
        history.load { [weak self] snapshot in
            Task { @MainActor in
                guard let self else { return }
                self.pending = false
                if self.needsReload {
                    self.needsReload = false
                    self.reload()
                } else {
                    self.entries = snapshot.entries
                }
            }
        }
    }

    func delete(_ notice: NoticeEntry, undo: UndoOffer) {
        guard let removed = try? history.remove(where: { $0.id == notice.id }), !removed.isEmpty else { return }
        entries.removeAll { $0.id == notice.id }
        reload()
        undo.show(localized("Deleted: \(notice.historyTitle)"), tip: localized("Restore this notice to History")) { [weak self, history] in
            try? history.restore(removed)
            self?.reload()
        }
    }
}

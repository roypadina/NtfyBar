import AppKit
import NtfyBarCore
import Sparkle

/// Sparkle updater: feed URL + public key come from Info.plist.
@MainActor enum Updates {
    static let notice = UpdateNotice(name: GuideApp.name, theme: GuideApp.theme,
        releaseNotes: URL(string: "https://github.com/roypadina/NtfyBar/blob/main/CHANGELOG.md")!,
        isBusy: { GuideApp.isBusy || GuideWindow.isShowing || PopupPanel.count > 0 },
        makeWay: { AppModel.shared.support.makeWay() },
        userCheck: { updater in
            StatusItem.shared.closePopover()
            updater.checkForUpdates()
        })
    static let controller: SPUStandardUpdaterController = {
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: notice, userDriverDelegate: presenter)
        notice.bind(controller.updater)
        controller.startUpdater()
        return controller
    }()

    static func check() { notice.checkForUpdates() }
    static func installOffered() {
        if notice.offeredVersion != nil { notice.showWhatsNew() } else { check() }
    }
    static var availableVersion: String? { notice.offeredVersion }
    static var canCheck: Bool { notice.canCheck }
    static var menuTitle: String { menuTitle(for: availableVersion) }
    static func menuTitle(for version: String?) -> String { version.map { localized("Install Update \($0)…") } ?? localized("Check for Updates…") }
    private static let presenter = Presenter()

    private final class Presenter: NSObject, @preconcurrency SPUStandardUserDriverDelegate {
        var supportsGentleScheduledUpdateReminders: Bool { true }

        func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
            let userInitiated = state.userInitiated
            MainActor.assumeIsolated {
                Updates.notice.standardUserDriverWillHandleShowingUpdate(handleShowingUpdate, forUpdate: update, state: state)
                guard handleShowingUpdate else { return }
                AppModel.shared.support.makeWay()
                NSApp.setActivationPolicy(.regular)
                // A "Check for Updates…" click forces it and guards the hand-back after the .regular switch (macOS 14+); scheduled reminders never steal focus.
                if userInitiated { NSApp.activate(ignoringOtherApps: true); AccessoryWindows.shared.keepFront(nil) } else { NSApp.activate() }
            }
        }

        func standardUserDriverWillShowReleaseNotesText(_ original: NSAttributedString, forUpdate item: SUAppcastItem,
                                                        withBundleDisplayVersion installed: String,
                                                        bundleVersion: String) -> NSAttributedString? {
            let notice = MainActor.assumeIsolated { Updates.notice }
            return notice.standardUserDriverWillShowReleaseNotesText(original, forUpdate: item,
                withBundleDisplayVersion: installed, bundleVersion: bundleVersion)
        }

        func standardUserDriverWillFinishUpdateSession() {
            DispatchQueue.main.async {  // after Sparkle's window has closed
                if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }
}

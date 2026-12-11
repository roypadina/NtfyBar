import NtfyBarCore
import SwiftUI

struct NtfyBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // Never @State/@StateObject here: SwiftUI may build throwaway copies of App (MeetAlert v1.5.2).
    private let model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model, engine: model.engine)
        } label: {
            MenuBarLabel(engine: model.engine)
        }

        Settings {
            SettingsView(model: model, engine: model.engine)
        }
        .windowResizability(.contentMinSize)
    }

    static let koFiURL = URL(string: "https://ko-fi.com/roypadina")!
    static let repoURL = URL(string: "https://github.com/roypadina/NtfyBar")!

    /// Template image bundled by Scripts/package_app.sh; `swift run` has no bundle resources, so it falls back to an SF Symbol.
    static let menuBarIcon: NSImage = {
        let image = NSImage(named: "menubar")
            ?? NSImage(systemSymbolName: "bell", accessibilityDescription: nil)
            ?? NSImage()
        image.isTemplate = true
        image.accessibilityDescription = "NtfyBar"
        return image
    }()
}

struct MenuBarLabel: View {
    let engine: Engine
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        // The label is always alive, so it hands the openSettings action to code that has no environment (reopen, Welcome).
        Group {
            if engine.config.isPaused(at: Date()) {
                Image(systemName: "bell.slash").accessibilityLabel("NtfyBar, paused")
            } else {
                Image(nsImage: NtfyBarApp.menuBarIcon)
            }
        }
        .onAppear { SettingsOpener.action = openSettings }
        .onChange(of: engine.config.pausedUntil) { _, _ in AppModel.shared.scheduleResume() }  // a reload or external edit can set a pause
        .onChange(of: engine.config.topics) { _, _ in AppModel.shared.hotkeys.apply(engine.config) }  // Settings, reload or external edit
        if engine.unreadCount > 0 {
            Text(engine.unreadCount > 99 ? "99+" : "\(engine.unreadCount)")
        }
    }
}

struct MenuContent: View {
    let model: AppModel
    let engine: Engine
    /// GuideKit's seen-version key: closing What's New changes it, so the "New" title refreshes (statics aren't tracked).
    @AppStorage("guide.newsSeenVersion") private var guideNewsSeen: String?

    var body: some View {
        if model.support.feedbackShowing {  // the feedback card is mouse-only; same four answers here
            Section("Feedback for NtfyBar") {
                Button("Report a Bug…") { FeedbackCardPanel.answer(.report(.bug)) }
                Button("Request a Feature…") { FeedbackCardPanel.answer(.report(.feature)) }
                Button("Not Now") { FeedbackCardPanel.answer(.notNow) }
                Button("Don't Ask Again") { FeedbackCardPanel.answer(.never) }
            }
            Divider()
        }
        if model.support.showing {  // the receipt card is mouse-only; same three answers here
            Section("Support NtfyBar") {
                Button("Tip a Coffee on Ko-fi ☕") { SupportPanel.respond(.support); SupportPanel.close() }
                Button("Ask Me in 2 Weeks") { SupportPanel.respond(.snooze); SupportPanel.close() }
                Button("Don't Ask Again") { SupportPanel.respond(.never); SupportPanel.close() }
            }
            Divider()
        }
        Text(StatusSummary.line(config: engine.config, states: engine.streamStates, now: Date()))

        if !engine.recent.isEmpty {
            Menu("Recent") {
                if let latest = engine.recent.first {
                    Button("Copy Latest Message") { model.performer.copy(latest.body) }
                    if SafeOpen.url(latest.ntfy.click) != nil {
                        Button("Open Latest Link") { model.performer.open(latest.ntfy.click) }
                    }
                    Divider()
                }
                ForEach(engine.recent) { m in
                    Button(model.recentTitle(m)) { model.showRecent(m) }
                }
            }
        }
        Button("Publish…") { PublishWindow.show(model: model) }
        Button("Mark All Read") { engine.markAllRead() }
            .disabled(engine.unreadCount == 0)
        Button("Dismiss All Popups") { PopupPanel.dismissAll() }  // always enabled: the popup list isn't observable

        Menu("Pause Notifications") {
            if engine.config.isPaused(at: Date()) {
                Button("Resume") { model.pause(until: nil) }
                Divider()
            }
            Button("For 15 Minutes") { model.pause(until: Date().addingTimeInterval(15 * 60)) }
            Button("For 1 Hour") { model.pause(until: Date().addingTimeInterval(3600)) }
            Button("Until Resumed") { model.pause(until: .distantFuture) }
        }
        Button("History…") { HistoryWindow.show(model: model) }

        Divider()

        Button(Updates.menuTitle) { Updates.check() }
        OpenSettingsButton()

        Divider()

        if #available(macOS 15, *) {  // hold ⌥: preview the feedback card without recording an ask
            Button(FeedbackKind.bug.menuTitle) { FeedbackWindow.show(.bug) }
                .modifierKeyAlternate(.option) {
                    Button("Show Feedback Prompt Now") { model.support.presentFeedback(record: false) }
                }
        } else {
            Button(FeedbackKind.bug.menuTitle) { FeedbackWindow.show(.bug) }
        }
        Button(FeedbackKind.feature.menuTitle) { FeedbackWindow.show(.feature) }

        Divider()

        Button("About NtfyBar") { AboutWindow.show() }
        if #available(macOS 15, *) {  // hold ⌥: every What's New page, unreleased ones too, for review
            Button("NtfyBar Guide") { GuideWindow.showTour() }
                .modifierKeyAlternate(.option) {
                    Button("Show All What's New Pages") { GuideWindow.showAllNews() }
                }
        } else {
            Button("NtfyBar Guide") { GuideWindow.showTour() }
        }
        if GuideLauncher.hasNews {
            let _ = guideNewsSeen  // read here so SwiftUI tracks it
            // shortcut: "New" in the title, as a SwiftUI menu badge isn't verified to render here; try .badge if it matters.
            Button(GuideLauncher.hasPendingNews ? "What's New in NtfyBar · New" : "What's New in NtfyBar") { GuideWindow.showNews() }
        }
        if #available(macOS 15, *) {  // hold ⌥: preview the support card without recording an ask
            Button("Support on Ko-fi ☕") { NSWorkspace.shared.open(NtfyBarApp.koFiURL) }
                .modifierKeyAlternate(.option) {
                    Button("Show Support Prompt Now") { model.support.present(record: false) }
                }
        } else {
            Button("Support on Ko-fi ☕") { NSWorkspace.shared.open(NtfyBarApp.koFiURL) }
        }

        Divider()

        Button("Quit NtfyBar") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q")
    }
}

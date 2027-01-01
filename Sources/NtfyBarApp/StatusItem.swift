import AppKit
import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

/// The bell in the menu bar. A click opens the panel of recent messages in a popover, a right click or Control-click the menu
/// (Settings › General › Clicking the bell opens swaps them). AppKit, not `MenuBarExtra`: that has no right-click menu and can't be closed from code.
@MainActor
final class StatusItem: NSObject, NSPopoverDelegate {
    static let shared = StatusItem()
    private var model: AppModel?
    private var item: NSStatusItem?
    private let popover = NSPopover()
    private let floats = PDFloatPanels(theme: Theme.look)
    /// While the popover is open: a click anywhere else or Escape closes it, even when the panel isn't key or focused
    /// (`.transient` alone missed clicks in other apps and Escape without a focused view).
    private var closeMonitors: [Any] = []
    private var observers: [NSObjectProtocol] = []

    func install(model: AppModel) {
        self.model = model
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        }
        popover.behavior = .transient
        popover.delegate = self
        self.item = item
        render()
    }

    var popoverShown: Bool { popover.isShown }
    /// The bell's window, where a snoozed support card flies to; nil while there is none.
    var iconWindow: NSWindow? { item?.button?.window }

    /// Before any window opens (AccessoryWindows) and on Escape.
    func closePopover() {
        floats.hideAll()
        if popover.isShown { popover.performClose(nil) }
    }

    private func render() {
        guard let model, let button = item?.button else { return }
        withObservationTracking {
            let config = model.engine.config, unread = model.engine.panelUnread.reduce(0) { $0 + $1.count }, paused = config.isPaused(at: Date())
            let image = paused ? NSImage(systemSymbolName: "bell.slash", accessibilityDescription: nil) : Self.bell
            image?.isTemplate = true
            button.image = image
            button.title = unread == 0 ? "" : unread > 99 ? "99+" : "\(unread)"
            button.setAccessibilityLabel(Self.label(unread: unread, paused: paused, opens: config.bellOpens))
            // No toolTip: on macOS 27 a status-item tooltip can stick on screen and follow the pointer.
        } onChange: { [weak self] in
            Task { @MainActor in  // fires once, before the change lands: re-read and re-subscribe
                self?.render()
                self?.model?.configChanged()
            }
        }
    }

    /// Template image bundled by Scripts/package_app.sh; `swift run` has no bundle resources, so it falls back to an SF Symbol.
    private static let bell = NSImage(named: "menubar") ?? NSImage(systemSymbolName: "bell", accessibilityDescription: nil)

    /// What VoiceOver says, with the way to the other half.
    static func label(unread: Int, paused: Bool, opens: BellOpens) -> String {
        let state = ["NtfyBar", unread > 0 ? localized("\(unread) unread") : nil, paused ? localized("paused") : nil]
            .compactMap { $0 }.joined(separator: localized(", "))
        return opens == .panel ? localized("\(state). Right-click or Control-click for the menu")
            : localized("\(state). Right-click or Control-click for recent messages")
    }

    /// A right click, or a Control-click.
    static func isSecondary(_ type: NSEvent.EventType?, _ flags: NSEvent.ModifierFlags) -> Bool { type == .rightMouseUp || flags.contains(.control) }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        guard let model else { return }
        let event = NSApp.currentEvent
        switch model.engine.config.bellOpens.opened(secondary: Self.isSecondary(event?.type, event?.modifierFlags ?? [])) {
        case .panel: togglePopover(sender)
        case .menu: showMenu()
        }
    }

    // MARK: panel

    private func togglePopover(_ button: NSStatusBarButton) {
        guard let model else { return }
        if popover.isShown { closePopover(); return }
        let room = (button.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? .greatestFiniteMagnitude
        let host = NSHostingController(rootView: RecentPanelView(list: RecentList(model: model), height: min(RecentPanelView.size.height, room - 40))
            .environment(\.pdFloats, floats.floats))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        // User click only: arrows and Return need a key window. Forceful: on macOS 14+ the front app can refuse `activate()`, and then the
        // first menu opened in the panel forces the activation, which closes that menu.
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        makePanelKey()
        watchForClose()
    }

    private func watchForClose() {
        guard closeMonitors.isEmpty else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            Task { @MainActor in self?.closePopover() }  // another app, the desktop, another menu-bar item
        }) { closeMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53, let self, self.popover.isShown else { return event }  // 53 = Escape
            self.closePopover()
            return nil
        }) { closeMonitors.append(local) }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.closePopover() }
            },
            // Activation lands after show(): key the panel then, or the first click only makes it key.
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.makePanelKey() }
            }]
    }

    private func makePanelKey() {
        guard popover.isShown, let window = popover.contentViewController?.view.window, !window.isKeyWindow else { return }
        window.makeKey()
    }

    func popoverDidShow(_ notification: Notification) {
        makePanelKey()
        if let window = popover.contentViewController?.view.window { floats.attach(window) }
    }

    func popoverWillClose(_ notification: Notification) {
        if let window = popover.contentViewController?.view.window { floats.detach(window) }
    }

    /// A closed popover drops its SwiftUI view, so it stops re-rendering on every message.
    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
        closeMonitors.forEach(NSEvent.removeMonitor)
        closeMonitors = []
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    // MARK: menu

    private func showMenu() {
        guard let item, let model else { return }
        closePopover()
        // shortcut: set-then-clear `menu` is the community way to open a status menu (popUpStatusItemMenu is deprecated); re-test on each macOS.
        item.menu = Self.makeMenu(model)
        item.button?.performClick(nil)
        item.menu = nil
    }

    /// The bell's menu, also the panel's ⋯ menu. Built per click, so it shows the current state.
    static func makeMenu(_ model: AppModel) -> NSMenu {
        let engine = model.engine
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, key: String = "", enabled: Bool = true, run: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, key: key, run: run)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        /// Hold ⌥: `other` in place of `title`.
        func add(_ title: String, run: @escaping () -> Void, option other: String, _ otherRun: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, run: run), alternate = ClosureMenuItem(title: other, run: otherRun)
            item.keyEquivalentModifierMask = []
            alternate.keyEquivalentModifierMask = .option
            alternate.isAlternate = true
            menu.addItem(item)
            menu.addItem(alternate)
        }
        func submenu(_ title: String, in target: NSMenu? = nil, _ fill: (NSMenu) -> Void) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: ""), sub = NSMenu()
            fill(sub)
            item.submenu = sub
            (target ?? menu).addItem(item)
        }

        if model.support.feedbackShowing {  // the feedback card is mouse-only; same four answers here
            menu.addItem(.sectionHeader(title: localized("Feedback for NtfyBar")))
            add(localized("Report a Bug…")) { FeedbackCardPanel.answer(.report(.bug)) }
            add(localized("Request a Feature…")) { FeedbackCardPanel.answer(.report(.feature)) }
            add(localized("Not Now")) { FeedbackCardPanel.answer(.notNow) }
            add(localized("Don't Ask Again")) { FeedbackCardPanel.answer(.never) }
            menu.addItem(.separator())
        }
        if model.support.showing {  // the receipt card is mouse-only; same three answers here
            menu.addItem(.sectionHeader(title: localized("Support NtfyBar")))
            add(localized("Tip a Coffee on Ko-fi ☕")) { SupportPanel.respond(.support); SupportPanel.close() }
            add(localized("Ask Me in 2 Weeks")) { SupportPanel.respond(.snooze); SupportPanel.close() }
            add(localized("Don't Ask Again")) { SupportPanel.respond(.never); SupportPanel.close() }
            menu.addItem(.separator())
        }
        add(StatusSummary.line(config: engine.config, states: engine.streamStates, now: Date()), enabled: false) {}
        if let latest = engine.recent.first {
            submenu(localized("Recent")) { sub in
                sub.addItem(ClosureMenuItem(title: localized("Copy Latest Message")) { model.performer.copy(latest.body, for: latest) })
                if SafeOpen.url(latest.ntfy.click) != nil {
                    sub.addItem(ClosureMenuItem(title: localized("Open Latest Link")) { model.performer.open(latest.ntfy.click, for: latest) })
                }
                sub.addItem(.separator())
                for m in engine.recent {
                    let hasFile = model.performer.savedFile(id: m.id) != nil || SafeOpen.url(m.ntfy.attachment?.url) != nil
                    let link = SafeOpen.url(m.ntfy.click)
                    submenu(model.recentTitle(m), in: sub) { message in
                        message.addItem(ClosureMenuItem(title: localized("Copy")) {
                            if hasFile { model.performer.useRecentFile(m, copy: true) }
                            else { model.performer.copy(AppModel.copyText(m), for: m) }
                        })
                        if let item = model.agentCopyItem(for: m) { message.addItem(item) }
                        message.addItem(ClosureMenuItem(title: localized("Open")) {
                            if hasFile {
                                model.performer.useRecentFile(m, copy: false)
                            } else if let link {
                                model.performer.open(link.absoluteString, for: m)
                                engine.markRead(m)
                            } else { model.showRecent(m) }
                        })
                        if hasFile || link != nil {
                            message.addItem(ClosureMenuItem(title: localized("Show Its Popup Again")) { model.showRecent(m) })
                        }
                    }
                }
            }
        }
        add(localized("Publish…")) { PublishWindow.show(model: model) }
        add(localized("Mark All Read"), enabled: engine.unreadCount > 0) { model.markRead(HistoryFilter()) }
        add(localized("Dismiss All Popups")) { PopupPanel.dismissAll(step: NoticeStep(what: .dismissed, who: .you)) }
        submenu(localized("Pause Notifications")) { sub in
            if engine.config.isPaused(at: Date()) {
                sub.addItem(ClosureMenuItem(title: localized("Resume")) { model.pause(until: nil) })
                sub.addItem(.separator())
            }
            sub.addItem(ClosureMenuItem(title: localized("For 15 Minutes")) { model.pause(until: Date().addingTimeInterval(15 * 60)) })
            sub.addItem(ClosureMenuItem(title: localized("For 1 Hour")) { model.pause(until: Date().addingTimeInterval(3600)) })
            sub.addItem(ClosureMenuItem(title: localized("Until Resumed")) { model.pause(until: .distantFuture) })
        }
        add(localized("History…")) { HistoryWindow.show(model: model) }
        add(localized("Open Downloads")) { model.performer.openFolder(engine.config.downloadFolder) }
        menu.addItem(.separator())
        add(Updates.menuTitle, enabled: Updates.canCheck) { Updates.installOffered() }
        add(localized("Settings…"), key: ",") { SettingsWindow.show() }
        menu.addItem(.separator())
        add(localized("Report a Bug…"), run: { FeedbackWindow.show(.bug) }, option: localized("Show Feedback Prompt Now")) { model.support.presentFeedback(record: false) }  // no ask recorded
        add(localized("Request a Feature…")) { FeedbackWindow.show(.feature) }
        menu.addItem(.separator())
        add(localized("About NtfyBar")) { AboutWindow.show() }
        add(localized("NtfyBar Guide"), run: { GuideWindow.showTour() }, option: localized("Show All What's New Pages")) { GuideWindow.showAllNews() }  // unreleased ones too, for review
        if GuideLauncher.hasNews {
            add(GuideLauncher.hasPendingNews ? localized("What's New in NtfyBar · New") : localized("What's New in NtfyBar")) { GuideWindow.showNews() }
        }
        add(localized("Support on Ko-fi ☕"), run: { NSWorkspace.shared.open(NtfyBarApp.koFiURL) }, option: localized("Show Support Prompt Now")) { model.support.present(record: false) }
        menu.addItem(.separator())
        add(localized("Quit NtfyBar"), key: "q") { NSApp.terminate(nil) }
        return menu
    }
}

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, key: String = "", run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: key)
        target = self
    }

    required init(coder: NSCoder) { fatalError("unused") }

    @objc private func fire() { run() }
}

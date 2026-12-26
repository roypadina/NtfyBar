import AppKit
import SwiftUI

/// The Settings window's panes, in order. The raw value is what `settingsTab` remembers.
@MainActor
enum SettingsPane: String, CaseIterable {
    case general, topics, servers, rules, plugins, about

    var label: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .topics: "bell.badge"
        case .servers: "server.rack"
        case .rules: "bolt"
        case .plugins: "puzzlepiece.extension"
        case .about: "info.circle"
        }
    }

    @ViewBuilder func view(_ model: AppModel) -> some View {
        Group {
            switch self {
            case .general: GeneralTab(model: model, engine: model.engine, notifier: model.notifier)
            case .topics: TopicsTab(model: model, engine: model.engine)
            case .servers: ServersTab(engine: model.engine)
            case .rules: RulesTab(engine: model.engine)
            case .plugins: PluginsTab(model: model, engine: model.engine)
            case .about: AboutTab()
            }
        }
        .frame(minWidth: SettingsWindow.least.width, maxWidth: .infinity, minHeight: SettingsWindow.least.height, maxHeight: .infinity)
        .windowLook()
    }
}

/// Own window, not a SwiftUI `Settings` scene: opening that needs a live SwiftUI view, and the bell is AppKit.
/// `NSTabViewController` keeps the tabs as toolbar icons; a SwiftUI `TabView` in a plain window would draw them inside it.
@MainActor
enum SettingsWindow {
    static let least = NSSize(width: 820, height: 580)
    private static var window: NSWindow?

    static func show(_ pane: SettingsPane? = nil) {
        if window?.isVisible != true { UsageData.count("settingsOpened") }  // a click on an open window is not an open
        let w = window ?? make(AppModel.shared)
        window = w
        if let pane, let tabs = w.contentViewController as? SettingsTabs { tabs.select(pane) }
        AccessoryWindows.shared.show(w)
    }

    static func make(_ model: AppModel) -> NSWindow {
        let tabs = SettingsTabs()
        tabs.tabStyle = .toolbar
        for pane in SettingsPane.allCases {
            let host = NSHostingController(rootView: pane.view(model))
            host.sizingOptions = []  // the window keeps the size the user gave it
            let item = NSTabViewItem(viewController: host)
            item.identifier = pane.rawValue
            item.label = pane.label
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.label)
            tabs.addTabViewItem(item)
        }
        tabs.select(UserDefaults.standard.string(forKey: SettingsTabs.lastPaneKey).flatMap(SettingsPane.init) ?? .general)  // reopen on the last pane (SET-3)
        let w = NSWindow(contentViewController: tabs)
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.title = tabs.tabViewItems[tabs.selectedTabViewItemIndex].label
        w.isReleasedWhenClosed = false
        w.contentMinSize = least
        w.setContentSize(NSSize(width: 900, height: 680))
        w.center()
        w.setFrameAutosaveName("SettingsWindow")
        return w
    }
}

/// The title follows the selected pane, and the pane is remembered for the next open.
final class SettingsTabs: NSTabViewController {
    static let lastPaneKey = "settingsTab"

    func select(_ pane: SettingsPane) {
        if let i = tabViewItems.firstIndex(where: { $0.identifier as? String == pane.rawValue }) { selectedTabViewItemIndex = i }
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        guard let tabViewItem, let window = view.window else { return }  // building the tabs selects the first one: not the user's choice
        window.title = tabViewItem.label
        UserDefaults.standard.set(tabViewItem.identifier as? String, forKey: Self.lastPaneKey)
    }
}

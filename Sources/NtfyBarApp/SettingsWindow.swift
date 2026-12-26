import AppKit
import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

/// The Settings window's pages, in order. The raw value is what `settingsTab` remembers.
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

    @ViewBuilder func view(_ model: AppModel, _ edits: SettingsEdits) -> some View {
        switch self {
        case .general: GeneralTab(model: model, engine: model.engine, notifier: model.notifier, edits: edits)
        case .topics: TopicsTab(model: model, engine: model.engine, edits: edits)
        case .servers: ServersTab(engine: model.engine, edits: edits)
        case .rules: RulesTab(engine: model.engine, edits: edits)
        case .plugins: PluginsTab(model: model, engine: model.engine, edit: edits.plugins)
        case .about: AboutTab()
        }
    }
}

/// Own window, not a SwiftUI `Settings` scene: opening that needs a live SwiftUI view, and the bell is AppKit.
@MainActor
enum SettingsWindow {
    static let size = NSSize(width: 940, height: 680)
    private static var window: NSWindow?
    private static let edits = SettingsEdits()

    static func owns(_ other: Any?) -> Bool { window != nil && other as? NSWindow === window }

    static func show(_ pane: SettingsPane? = nil) {
        if let pane { UserDefaults.standard.set(pane.rawValue, forKey: SettingsRoot.pageKey) }  // an open window follows it
        if window?.isVisible != true {  // a click on an open window is not an open
            UsageData.count("settingsOpened")
            edits.opens += 1
        }
        let w = window ?? PDSettingsWindow.make(SettingsRoot(model: .shared, edits: edits), width: size.width, height: size.height,
                                                resizesWidth: true, autosave: "SettingsWindow")
        window = w
        AccessoryWindows.shared.show(w)
    }
}

/// The pages in a sidebar; the last one is remembered for the next open (SET-3).
struct SettingsRoot: View {
    static let pageKey = "settingsTab"
    let model: AppModel
    let edits: SettingsEdits
    @AppStorage(pageKey) private var pane = SettingsPane.general

    var body: some View {
        PDSettings(SettingsPane.allCases.map { pane in PDSettingsPage(pane.label, symbol: pane.symbol) { pane.view(model, edits) } },
                   selection: Binding(get: { pane.label }, set: { label in pane = SettingsPane.allCases.first { $0.label == label } ?? .general }))
            .fontDesign(.rounded)  // the system's own controls too
            .environment(\.pdTheme, Theme.look)
    }
}

/// What the pages were in the middle of. The sidebar builds a page anew each time it opens; an edit that isn't saved yet must
/// outlive a look at another page (a new topic needs a server first).
@MainActor @Observable
final class SettingsEdits {
    /// Counts the window's opens: it is kept while closed, so its pages don't appear anew.
    var opens = 0
    var topicId: UUID?
    var serverId: UUID?
    var ruleId: UUID?
    var newTopic: TopicEdit?
    var newServer: ServerEdit?
    var newRule: RuleEdit?
    let topic = Kept<TopicEdit>()
    let server = Kept<ServerEdit>()
    let rule = Kept<RuleEdit>()
    let plugins = PluginsEdit()
    /// What was selected in a list when + was pressed, for Cancel.
    @ObservationIgnored private var before: [PartialKeyPath<SettingsEdits>: UUID] = [:]

    typealias Selection = ReferenceWritableKeyPath<SettingsEdits, UUID?>
    typealias New<Edit> = ReferenceWritableKeyPath<SettingsEdits, Edit?>

    /// +: a new item beside the list, or the one already begun.
    func add<Edit>(_ new: New<Edit>, _ selection: Selection, _ make: () -> Edit) {
        if self[keyPath: new] == nil {
            before[selection] = self[keyPath: selection]
            self[keyPath: new] = make()
        }
        self[keyPath: selection] = nil
    }

    /// Cancel: the new item is gone, and what was selected before it is open again, unless another one was picked since. `ids`: the list's items.
    func cancel<Edit>(_ new: New<Edit>, _ selection: Selection, in ids: [UUID]) {
        self[keyPath: new] = nil
        self[keyPath: selection] = self[keyPath: selection] ?? ids.first { $0 == before[selection] } ?? ids.first
    }

    /// The edit of the one item that is open: another item starts a new one.
    final class Kept<Edit> {
        private var id: UUID?, edit: Edit?
        func callAsFunction(_ id: UUID, _ make: () -> Edit) -> Edit {
            if self.id == id, let edit { return edit }
            let new = make()
            (self.id, edit) = (id, new)
            return new
        }
    }
}

extension View {
    /// When the page appears, and when the window opens again on it.
    func onOpen(_ edits: SettingsEdits, perform: @escaping () -> Void) -> some View {
        onAppear(perform: perform).onChange(of: edits.opens) { perform() }
    }
}

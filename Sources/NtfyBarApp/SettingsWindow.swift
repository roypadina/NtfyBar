import AppKit
import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

/// The Settings window's pages, in order. The raw value is what `settingsTab` remembers.
@MainActor
enum SettingsPane: String, CaseIterable {
    case general, topics, servers, rules, plugins, about

    var label: String {
        switch self {
        case .general: localized("General")
        case .topics: localized("Topics")
        case .servers: localized("Servers")
        case .rules: localized("Rules")
        case .plugins: localized("Plugins")
        case .about: localized("About")
        }
    }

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

    static func owns(_ other: Any?) -> Bool { window != nil && other as? NSWindow === window }

    static func show(_ pane: SettingsPane? = nil) {
        let model = AppModel.shared
        let edits = model.settingsEdits
        if let pane { UserDefaults.standard.set(pane.rawValue, forKey: SettingsRoot.pageKey) }  // an open window follows it
        if window?.isVisible != true {  // a click on an open window is not an open
            UsageData.count("settingsOpened")
            edits.opens += 1
        }
        let w = window ?? PDSettingsWindow.make(SettingsRoot(model: model, edits: edits), width: size.width, height: size.height,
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
    var commandSystemChanges = 0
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

    func saveDrafts(into drafts: inout Drafts, config: Config, rules: [Rule]) {
        drafts.topics = snapshot(\.newTopic, \.topicId, topic, ids: config.topics.map(\.id)) { edit, _ in edit.stored }
        drafts.rules = snapshot(\.newRule, \.ruleId, rule, ids: rules.map(\.id)) { edit, _ in Drafts.RuleEdit(base: edit.base, draft: edit.draft) }
        drafts.servers = snapshot(\.newServer, \.serverId, server, ids: config.servers.map(\.id)) { $0.stored(isNew: $1) }
    }

    func restoreDrafts(_ drafts: Drafts, config: Config, rules: [Rule]) {
        restore(drafts.topics, \.newTopic, \.topicId, topic, ids: config.topics.map(\.id)) { TopicEdit($0, isNew: $1) }
        restore(drafts.rules, \.newRule, \.ruleId, rule, ids: rules.map(\.id)) { saved, _ in
            guard saved.base.id == saved.draft.id else { return nil }
            let edit = RuleEdit(saved.base)
            edit.draft = saved.draft
            return edit
        }
        restore(drafts.servers, \.newServer, \.serverId, server, ids: config.servers.map(\.id)) { saved, isNew in
            let base = isNew ? ServerConfig(id: saved.id, url: "https://") : config.server(saved.id)
            return base.map { ServerEdit(saved, base: $0) }
        }
    }

    private func snapshot<Edit: KeptEdit, Stored: Codable>(
        _ new: New<Edit>, _ selection: Selection, _ kept: Kept<Edit>, ids: [UUID], _ store: (Edit, Bool) -> Stored
    ) -> Drafts.Selection<Stored>? {
        let existing = kept.dirtyEdit.flatMap { ids.contains($0.base.id) ? store($0, false) : nil }  // a removed one is gone
        let added = self[keyPath: new].flatMap { $0.isClean ? nil : store($0, true) }
        guard existing != nil || added != nil else { return nil }
        return .init(existing: existing, new: added, selected: self[keyPath: selection], beforeNew: before[selection])
    }

    private func restore<Edit: KeptEdit, Stored: Codable>(
        _ saved: Drafts.Selection<Stored>?, _ new: New<Edit>, _ selection: Selection, _ kept: Kept<Edit>,
        ids: [UUID], _ make: (Stored, Bool) -> Edit?
    ) {
        guard let saved else { return }
        let existing = saved.existing.flatMap { make($0, false) }.flatMap { ids.contains($0.base.id) ? $0 : nil }
        if let existing { kept.restore(existing) }
        let added = saved.new.flatMap { make($0, true) }
        self[keyPath: new] = added
        self[keyPath: selection] = saved.selected.flatMap { ids.contains($0) ? $0 : nil }
            ?? (added == nil ? existing?.base.id : nil)
        before[selection] = saved.beforeNew
    }

    @MainActor protocol KeptEdit: AnyObject {
        associatedtype Item: Codable & Equatable & Identifiable where Item.ID == UUID
        var base: Item { get }
        var isClean: Bool { get }
        func follow(_ item: Item)
    }

    /// A clean editor follows the stored item; a draft with edits keeps its original base.
    @MainActor final class Kept<Edit: KeptEdit> {
        private var id: UUID?, edit: Edit?
        private var pending: Edit.Item?

        var dirtyEdit: Edit? { edit.flatMap { $0.isClean ? nil : $0 } }

        func restore(_ restored: Edit) {
            (id, edit, pending) = (restored.base.id, restored, nil)
        }

        func callAsFunction(_ id: UUID, _ make: () -> Edit) -> Edit {
            if self.id == id, let edit {
                guard edit.isClean else { pending = nil; return edit }
                let current = make().base
                if edit.base == current {
                    pending = nil
                } else if pending != current {
                    pending = current
                    // Apply after SwiftUI finishes evaluating the page.
                    Task { [weak self, weak edit] in
                        guard let self, let edit, self.edit === edit, pending == current else { return }
                        pending = nil
                        if edit.isClean { edit.follow(current) }
                    }
                }
                return edit
            }
            let new = make()
            pending = nil
            (self.id, edit) = (id, new)
            return new
        }

        static func merge(_ draft: Edit.Item, basedOn base: Edit.Item, into present: Edit.Item) throws -> Edit.Item {
            func fields(_ item: Edit.Item) throws -> [String: Any] {
                let data = try ConfigStore.encoder.encode(item)
                return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            }
            func encoded(_ value: Any?) throws -> Data? {
                try value.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .fragmentsAllowed]) }
            }
            func merge(_ edited: [String: Any], _ old: [String: Any], _ present: [String: Any]) throws -> [String: Any] {
                var out = present
                for key in Set(old.keys).union(edited.keys) where try encoded(old[key]) != encoded(edited[key]) {
                    if let e = edited[key] as? [String: Any], let o = old[key] as? [String: Any], let p = present[key] as? [String: Any] {
                        out[key] = try merge(e, o, p)
                    } else { out[key] = edited[key] }
                }
                return out
            }
            let merged = try merge(fields(draft), fields(base), fields(present))
            return try ConfigStore.decoder.decode(Edit.Item.self, from: JSONSerialization.data(withJSONObject: merged))
        }
    }
}

extension View {
    /// When the page appears, and when the window opens again on it.
    func onOpen(_ edits: SettingsEdits, perform: @escaping () -> Void) -> some View {
        onAppear(perform: perform).onChange(of: edits.opens) { perform() }
    }
}

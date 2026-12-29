import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

struct RulesTab: View {
    let engine: Engine
    @Bindable var edits: SettingsEdits
    @State private var confirmRemove = false

    private var rules: [Rule] { engine.rules.rules }

    var body: some View {
        HStack(spacing: 0) {
            SidebarPane(selection: $edits.ruleId, onAdd: addRule, onRemove: { confirmRemove = true }, removeDisabled: edits.ruleId == nil) {
                ForEach(rules) { r in
                    HStack(spacing: 6) {
                        Toggle(r.shownName, isOn: Binding(get: { r.enabled }, set: { on in
                            try? engine.updateRules { rs in
                                if let i = rs.firstIndex(where: { $0.id == r.id }) { rs[i].enabled = on }
                            }
                        }))
                        .labelsHidden().toggleStyle(.checkbox)
                        SidebarWords(title: r.shownName, subtitle: scope(r), enabled: r.enabled)
                    }
                    .pdItem(selected: edits.ruleId == r.id, rowHeight: SidebarRow.height).tag(r.id)
                }
            } extraButtons: {
                Button { move(-1) } label: { Image(systemName: "arrow.up").frame(height: 10) }.pdButton(small: true, tip: localized("Move Up"))
                    .accessibilityLabel("Move Up").disabled(edits.ruleId == nil)
                Button { move(1) } label: { Image(systemName: "arrow.down").frame(height: 10) }.pdButton(small: true, tip: localized("Move Down"))
                    .accessibilityLabel("Move Down").disabled(edits.ruleId == nil)
            }
            if let new = edits.newRule {
                RuleEditor(engine: engine, edit: new, onCancel: { edits.cancel(\.newRule, \.ruleId, in: rules.map(\.id)) }) { saved in
                    edits.newRule = nil
                    edits.ruleId = saved
                }
                .id("new")
            } else if let id = edits.ruleId, let rule = rules.first(where: { $0.id == id }) {
                RuleEditor(engine: engine, edit: edits.rule(id) { RuleEdit(rule) }, onRemove: { confirmRemove = true }) { _ in }.id(id)
            } else {
                EmptyPane(icon: "bolt.badge.clock", title: rules.isEmpty ? localized("No rules") : localized("Select a rule"),
                           text: localized("Rules are exceptions to a topic's plan: when a message matches, also do something — or do it instead. To change what a topic always does, edit the topic in Topics."))
            }
        }
        .onOpen(edits) { if edits.ruleId == nil, edits.newRule == nil { edits.ruleId = rules.first?.id } }
        .alert("Remove this rule?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func addRule() {
        edits.add(\.newRule, \.ruleId) { RuleEdit(Rule(name: "New rule")) }
    }

    /// "Instead · NAS · Monitoring +2": which topics the rule touches, so the top-to-bottom order reads.
    private func scope(_ r: Rule) -> String {
        let labels = r.topicIds.filter { $0 != Rule.noTopic }.compactMap { engine.config.topic($0)?.localizedLabel }
        if !r.topicIds.isEmpty && labels.isEmpty { return localized("Choose its topics") }
        let first = labels.prefix(2).joined(separator: " · ")
        let topics = r.topicIds.isEmpty ? localized("Any topic") : labels.count > 2 ? "\(first) +\(labels.count - 2)" : first
        return r.skipTopicDefaults ? localized("Instead") + " · " + topics : topics
    }

    private func remove() {
        guard let id = edits.ruleId else { return }
        try? engine.updateRules { $0.removeAll { $0.id == id } }
        edits.ruleId = rules.first?.id
    }

    private func move(_ delta: Int) {
        guard let id = edits.ruleId else { return }
        try? engine.updateRules { rs in
            guard let i = rs.firstIndex(where: { $0.id == id }), rs.indices.contains(i + delta) else { return }
            rs.swapAt(i, i + delta)
        }
    }
}

/// A rule being edited: nothing is stored before Save.
@MainActor @Observable
final class RuleEdit: SettingsEdits.KeptEdit {
    private(set) var base: Rule
    var draft: Rule
    var status = ""
    var isClean: Bool { draft == base }
    init(_ rule: Rule) { (base, draft) = (rule, rule) }

    var shownName: String {
        get { draft.shownName }
        set { draft.name = newValue }
    }

    func follow(_ rule: Rule) { (base, draft) = (rule, rule) }
}

struct RuleEditor: View {
    let engine: Engine
    @Bindable var edit: RuleEdit
    var onRemove: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil
    let onDone: (UUID?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            PDPane {
                PDGroup { PDField(localized("Rule name"), text: $edit.shownName) }
                PDGroup(localized("Topics")) {
                    PDBlock {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 6) {
                            Toggle("Any topic", isOn: Binding(get: { edit.draft.topicIds.isEmpty }, set: { if $0 { edit.draft.topicIds = [] } }))
                            ForEach(engine.config.topics) { t in
                                Toggle(t.localizedLabel, isOn: Binding(
                                    get: { edit.draft.topicIds.contains(t.id) },
                                    set: { on in
                                        if on {
                                            edit.draft.topicIds.removeAll { engine.config.topic($0) == nil }
                                            if !edit.draft.topicIds.contains(t.id) { edit.draft.topicIds.append(t.id) }
                                        } else { edit.draft.topicIds.removeAll { $0 == t.id } }
                                    }))
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                StepList(title: localized("Conditions"), kind: .condition, steps: $edit.draft.conditions, engine: engine, matchMode: $edit.draft.matchMode)
                PDGroup(localized("Then"), caption: edit.draft.skipTopicDefaults
                    ? localized("For matching messages the topic's plan (notification, popup, sound, copy, download, command) is skipped; only the actions below run.")
                    : localized("The topic's plan runs as usual, plus the actions below.")) {
                    PDBlock {
                        Picker("Then", selection: $edit.draft.skipTopicDefaults) {
                            Text("Also do the actions below").tag(false)
                            Text("Instead of the topic's plan").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                }
                StepList(title: localized("Actions"), kind: .action, steps: $edit.draft.actions, engine: engine)
            }
            PDSaveBar(done: edit.status) {
                if onRemove != nil {
                    Button("Remove Rule…", role: .destructive) { onRemove?() }.pdButton(tip: localized("Delete this rule"))
                }
                if let onCancel { CancelNew(tip: localized("Don't add this rule (Esc)"), action: onCancel) } else { DiscardEdit(edit: edit) { edit.status = "" } }
                Button("Save", action: save).keyboardShortcut(.defaultAction).pdButton(.filled, tip: localized("Save this rule (↩)"))
            }
        }
        .onExitCommand(perform: onCancel)  // Escape while typing in a field never reaches the button
    }

    private func save() {
        var rule = edit.draft
        // The list's checkbox owns "enabled"; don't overwrite it with this editor's older copy.
        rule.enabled = engine.rules.rules.first { $0.id == rule.id }?.enabled ?? true
        do {
            try engine.updateRules { rs in
                if let i = rs.firstIndex(where: { $0.id == rule.id }) {
                    rule = try SettingsEdits.Kept<RuleEdit>.merge(rule, basedOn: edit.base, into: rs[i])
                    rule.enabled = rs[i].enabled
                    rs[i] = rule
                } else { rs.append(rule) }
            }
        } catch {
            edit.status = localized("Couldn't save the rule.")
            return
        }
        edit.follow(rule)
        edit.status = localized("Saved")
        onDone(rule.id)
    }
}

/// Conditions or actions. Pass `matchMode` for conditions.
struct StepList: View {
    let title: String
    let kind: ProviderKind
    @Binding var steps: [RuleStep]
    let engine: Engine
    var matchMode: Binding<Rule.MatchMode>?

    var body: some View {
        let catalog = engine.dispatcher.rules.registry.catalog(kind)
        PDGroup(title) {
            if let matchMode {
                PDBlock {
                    Picker("Match", selection: matchMode) {
                        Text("Match ALL conditions").tag(Rule.MatchMode.all)
                        Text("Match ANY condition").tag(Rule.MatchMode.any)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
            }
            if steps.isEmpty {
                PDNothing(kind == .condition ? localized("No conditions — this rule never runs. To change what a topic always does, edit its plan in Topics.")
                                             : localized("No actions yet."))
            }
            ForEach($steps) { $step in
                StepRow(step: $step, catalog: catalog, engine: engine) { steps.removeAll { $0.id == step.id } }
            }
            PDBlock {
                Button { steps.append(RuleStep(catalog.first?.id ?? "")) } label: {
                    Label(kind == .condition ? "Add condition" : "Add action", systemImage: "plus")
                }
                .pdButton(small: true, tip: kind == .condition ? localized("One more thing to match") : localized("One more thing to do"))
            }
        }
    }
}

/// Provider picker + ⓘ description popover + trash; its params are the lines under it, a little further in.
struct StepRow: View {
    @Binding var step: RuleStep
    let catalog: [ProviderDescriptor]
    let engine: Engine
    let onDelete: () -> Void
    @State private var showHelp = false

    var body: some View {
        let descriptor = catalog.first { $0.id == step.providerId }
        PDBlock {
            HStack(spacing: 8) {
                Picker("Step", selection: $step.providerId) {
                    if descriptor == nil {
                        Text("\(step.providerId) (plugin unavailable)").tag(step.providerId)
                    }
                    ForEach(catalog) { d in
                        Text(d.packageId.map { "\(engine.pluginName($0)) › \(d.shownName)" } ?? d.shownName).tag(d.id)
                    }
                }
                .labelsHidden().frame(width: 240, alignment: .leading)
                .help(descriptor?.shownDescription ?? "")
                if let d = descriptor {
                    Button { showHelp.toggle() } label: { Image(systemName: "info.circle") }
                        .buttonStyle(.borderless).foregroundStyle(Theme.look.secondaryInk)
                        .accessibilityLabel("Description")
                        .popover(isPresented: $showHelp) { Text(d.shownDescription).padding().frame(maxWidth: 320) }
                }
                Spacer(minLength: 0)
                Button(role: .destructive) { onDelete() } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    .help("Delete Step").accessibilityLabel("Delete Step")
            }
        }
        if let d = descriptor {
            ForEach(d.params, id: \.key) { ParamField(spec: $0, plugin: d.packageId != nil, params: $step.params, engine: engine).padding(.leading, 16) }
        }
    }
}

/// One setting of a rule's step or of a topic's plugin card.
struct ParamField: View {
    let spec: ParamSpec
    let plugin: Bool
    @Binding var params: Params
    let engine: Engine

    var body: some View {
        switch spec.kind {
        case .bool:
            PDToggle(spec.shownLabel(plugin: plugin), isOn: Binding(get: { spec.bool(in: params) }, set: { params[spec.key] = .bool($0) }))
        case .topic:
            PDPicker(spec.shownLabel(plugin: plugin), selection: Binding(get: { params.string(spec.key) ?? "" }, set: { params[spec.key] = .string($0) })) {
                Text("Choose…").tag("")
                ForEach(engine.config.topics) { t in Text(t.localizedLabel).tag(t.id.uuidString) }
            }
        case .choice:
            PDPicker(spec.shownLabel(plugin: plugin), selection: Binding(get: { params.string(spec.key) ?? spec.choices?.first ?? "" },
                                                    set: { params[spec.key] = .string($0) })) {
                ForEach(spec.choices ?? [], id: \.self) { Text(spec.shownChoice($0, plugin: plugin)).tag($0) }
            }
        case .number:
            PDField(spec.shownLabel(plugin: plugin), text: Binding(get: { params.string(spec.key) ?? "" },
                                              set: { params[spec.key] = Double($0).map(JSONValue.number) ?? ($0.isEmpty ? nil : .string($0)) }),
                    prompt: spec.shownPlaceholder(plugin: plugin), width: 80)
        case .text:
            PDField(spec.shownLabel(plugin: plugin), text: Binding(get: { params.string(spec.key) ?? "" }, set: { params[spec.key] = .string($0) }), prompt: spec.shownPlaceholder(plugin: plugin))
        }
    }
}

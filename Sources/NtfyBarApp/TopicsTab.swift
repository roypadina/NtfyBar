import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

struct TopicsTab: View {
    let model: AppModel
    let engine: Engine
    @Bindable var edits: SettingsEdits
    @State private var confirmDelete = false

    var body: some View {
        HStack(spacing: 0) {
            SidebarPane(selection: $edits.topicId, onAdd: addTopic, onRemove: { confirmDelete = true }, removeDisabled: edits.topicId == nil) {
                ForEach(engine.config.topics) { t in
                    // Subtitle is the plan, never the topic name (a secret).
                    SidebarRow(enabled: t.enabled, icon: t.enabled ? "bell.fill" : "bell.slash.fill", title: t.localizedLabel, subtitle: planSummary(t))
                        .pdItem(selected: edits.topicId == t.id, rowHeight: SidebarRow.height).tag(t.id).help(planSummary(t))
                }
            } extraButtons: { EmptyView() }
            if let new = edits.newTopic {
                TopicEditor(model: model, engine: engine, edit: new, onCancel: { edits.cancel(\.newTopic, \.topicId, in: engine.config.topics.map(\.id)) }) { saved in
                    edits.newTopic = nil
                    edits.topicId = saved
                }
                .id("new")
            } else if let id = edits.topicId, let topic = engine.config.topic(id) {
                TopicEditor(model: model, engine: engine, edit: edits.topic(id) { TopicEdit(topic) }, onRemove: { confirmDelete = true }) { _ in }.id(id)
            } else {
                EmptyPane(icon: "bell.badge", title: engine.config.topics.isEmpty ? localized("No topics yet") : localized("Select a topic"),
                           text: localized("Add a topic with +. Use the same topic name as in the ntfy app on your phone."))
            }
        }
        .onOpen(edits) { if edits.topicId == nil, edits.newTopic == nil { edits.topicId = engine.config.topics.first?.id } }
        .alert("Remove this topic?", isPresented: $confirmDelete) {
            Button("Remove", role: .destructive) { removeSelected() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("NtfyBar stops listening to it and deletes its message history.")
        }
    }

    private func addTopic() {
        guard let server = engine.config.servers.first else { return }
        edits.add(\.newTopic, \.topicId) { TopicEdit(TopicConfig(serverId: server.id, topic: "", label: ""), isNew: true) }
    }

    private func removeSelected() {
        guard let id = edits.topicId else { return }
        do { try engine.removeTopic(id) } catch { NSSound.beep() }
        edits.topicId = engine.config.topics.first?.id
    }

    /// The Default band's plan, plus the important one or markers — e.g. "Popup 10 s · high and up: Popup, stays · 1 rule".
    private func planSummary(_ t: TopicConfig) -> String {
        func plan(_ b: AlertBand) -> String {
            let card = t.popup.card.map { cardName($0, engine) }
            return switch b.show {
            case .nothing: localized("Nothing")
            case .notification: localized("Notification")
            case .popup: card ?? (b.timeoutSec == 0 ? localized("Popup, stays") : localized("Popup \(durationLabel(b.timeoutSec))"))
            case .both: card.map { localized("\($0) + notification") } ?? localized("Notification + popup")
            }
        }
        let base = plan(t.band(3))
        var fields = [base]
        switch t.planShape {
        case .same: break
        case .important(minPriority: 4): fields.append(localized("high and up: \(plan(t.band(5)))"))
        case .important: fields.append(localized("urgent: \(plan(t.band(5)))"))
        case .custom: fields.append(localized("by priority"))
        }
        let n = rulesTouching(t.id, engine).count
        if n > 0 { fields.append(n == 1 ? localized("1 rule") : localized("\(n) rules")) }
        if t.isMuted(at: Date()) { fields.insert(localized("Muted"), at: 0) }
        return fields.joined(separator: " · ")
    }
}

/// "Stays", "10 s", "2 min".
private func durationLabel(_ sec: Int) -> String {
    sec == 0 ? localized("Stays") : sec >= 60 && sec % 60 == 0 ? localized("\(sec / 60) min") : localized("\(sec) s")
}

/// A plugin card's name: its plugin's ("Alert Card"), else the provider's; the id when unavailable.
@MainActor
private func cardName(_ card: PluginCard, _ engine: Engine) -> String {
    guard let d = engine.dispatcher.rules.registry.descriptors[card.providerId] else { return card.providerId }
    return d.packageId.map(engine.pluginName) ?? d.shownName
}

@MainActor
private func rulesTouching(_ topicId: UUID, _ engine: Engine) -> [Rule] {
    engine.rules.rules.filter { $0.topicIds.isEmpty || $0.topicIds.contains(topicId) }
}

/// A topic being edited: nothing is stored before Save.
@MainActor @Observable
final class TopicEdit: SettingsEdits.KeptEdit {
    let isNew: Bool
    private(set) var base: TopicConfig
    var draft: TopicConfig
    var mode: TopicConfig.PlanShape
    var commandOn: Bool
    /// Under the editor: what is wrong, what is going on, or what worked.
    var problem = ""
    var busy = ""
    var done = ""

    var isClean: Bool { draft == base && (mode == base.planShape || mode == .custom) && commandOn == (base.command != nil) }
    var threshold: Int { if case let .important(priority) = mode { priority } else { 6 } }

    init(_ topic: TopicConfig, isNew: Bool = false) {
        (self.isNew, base, draft, mode, commandOn) = (isNew, topic, topic, topic.planShape, topic.command != nil)
    }

    convenience init?(_ saved: Drafts.TopicEdit, isNew: Bool) {
        guard saved.base.id == saved.draft.id else { return nil }
        self.init(saved.base, isNew: isNew)
        draft = saved.draft
        mode = saved.custom ? .custom : saved.importantPriority.map { .important(minPriority: $0) } ?? .same
        commandOn = saved.commandOn
    }

    var stored: Drafts.TopicEdit {
        let threshold: Int? = if case .important(let priority) = mode { priority } else { nil }
        return .init(base: base, draft: draft, custom: mode == .custom, importantPriority: threshold, commandOn: commandOn)
    }

    func follow(_ topic: TopicConfig) {
        (base, draft, mode, commandOn) = (topic, topic, topic.planShape, topic.command != nil)
    }

    func useCustomPlan() {
        draft.alerts = Dictionary(uniqueKeysWithValues: TopicConfig.priorities.map { (String($0), draft.band($0)) })
        mode = .custom
    }

    func useImportantPlan(_ priority: Int) {
        mode = .important(minPriority: priority)
        setGroup(important: false, draft.band(3))
        setGroup(important: true, draft.band(5))
    }

    func setGroup(important: Bool, _ band: AlertBand) {
        for priority in TopicConfig.priorities where (priority >= threshold) == important { draft.alerts[String(priority)] = band }
    }

    static func commandPermissionTopic(_ topic: TopicConfig) -> TopicConfig {
        var normalized = topic
        normalized.topic = normalized.topic.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized
    }

    func commandPermission(_ field: WritableKeyPath<TopicConfig, String?>, config: Config) -> Bool {
        draft[keyPath: field].map { $0 == config.commandIdentity(for: Self.commandPermissionTopic(draft)) } ?? false
    }

    func setCommandPermission(_ field: WritableKeyPath<TopicConfig, String?>, on: Bool, config: Config) {
        draft[keyPath: field] = on ? config.commandIdentity(for: Self.commandPermissionTopic(draft)) : nil
    }

    func commandPermissionChanged(config: Config) -> Bool {
        (draft.commandsReadFor != nil && !commandPermission(\.commandsReadFor, config: config))
            || (draft.commandsSendFor != nil && !commandPermission(\.commandsSendFor, config: config))
    }

    static func clearStaleCommandPermissions(_ topic: inout TopicConfig, config: Config) -> Bool {
        let staleRead = topic.commandsReadFor != nil && !config.commandsMayRead(topic)
        let staleSend = topic.commandsSendFor != nil && !config.commandsMaySend(topic)
        if staleRead { topic.commandsReadFor = nil }
        if staleSend { topic.commandsSendFor = nil }
        return staleRead || staleSend
    }

    struct ValidationError: Error {
        let message: String
    }

    func say(problem: String = "", busy: String = "", done: String = "") { (self.problem, self.busy, self.done) = (problem, busy, done) }
}

struct TopicEditor: View {
    let model: AppModel
    let engine: Engine
    @Bindable var edit: TopicEdit
    var onRemove: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil
    let onDone: (UUID?) -> Void
    @State private var confirmSimplify = false

    private var draft: TopicConfig { edit.draft }
    private var mode: TopicConfig.PlanShape { edit.mode }

    private static let timeouts = [0, 5, 10, 15, 20, 30, 60, 120, 300]
    static let sounds = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi",
                                 "Submarine", "Tink"]

    var body: some View {
        VStack(spacing: 0) {
            PDPane {
                PDGroup(localized("Subscription"), caption: localized("Anyone who knows a topic name on a public server can read and send to it. Pick a long random one — and keep it out of screenshots.")) {
                    PDField(localized("Label"), text: $edit.draft.label, prompt: localized("Shown in menus and popups"))
                    PDPicker(localized("Server"), selection: $edit.draft.serverId) {
                        ForEach(engine.config.servers) { s in
                            Text(ServerConfig.validatedURL(s.url)?.host() ?? s.url).tag(s.id)
                        }
                    }
                    PDLine(localized("Topic")) {
                        HStack(spacing: PDSpace.gap) {
                            TextField("Topic", text: $edit.draft.topic, prompt: example(localized("e.g. ntfybar-k3Xq9Lw2…"))).labelsHidden()
                                .font(.system(size: 12, design: .monospaced)).fontDesign(.monospaced).pdField(width: 240)
                            Button("Random") { edit.draft.topic = TopicConfig.randomName() }.pdButton(small: true, tip: localized("A long name nobody can guess"))
                        }
                    }
                    PDToggle(localized("Enabled"), isOn: $edit.draft.enabled)
                    if !edit.isNew, let saved = engine.config.topic(draft.id) { muteRow(saved) }
                }

                PDGroup(localized("Command line")) {
                    Group {
                        PDToggle(localized("Commands may read its messages"), isOn: permissionBinding(\.commandsReadFor))
                        PDToggle(localized("Commands may send to it"), isOn: permissionBinding(\.commandsSendFor))
                    }
                    .disabled(engine.config.commandIdentity(for: TopicEdit.commandPermissionTopic(draft)) == nil)
                    if edit.commandPermissionChanged(config: engine.config) {
                        PDBlock { PDCaption(localized("Command permissions turn off when the topic name or server changes.")) }
                    }
                }

                if mode == .custom {
                    PDGroup(localized("When a message arrives"), caption: localized("Each priority has its own row (the sender sets it: ntfy header Priority: 1–5). Use simple settings… replaces the rows with one plan plus one for important messages.")) {
                        PDLine(localized("Custom per priority")) {
                            Button("Use simple settings…") { confirmSimplify = true }.pdButton(small: true, tip: localized("One plan, and one for important messages"))
                        }
                        ForEach(TopicConfig.priorities, id: \.self) { p in bandRow(p) }
                    }
                } else {
                    PDGroup(localized("When a message arrives"), caption: localized("Sounds are macOS system sounds. A notification with no sound here keeps the system notification sound.")) {
                        planRows(Binding(get: { draft.band(3) }, set: { edit.setGroup(important: false, $0) }))
                        PDToggle(localized("Handle important messages differently"), isOn: importantOn)
                        PDBlock {
                            Button("Custom per priority…", action: edit.useCustomPlan)
                                .pdButton(small: true, tip: localized("Set a plan for each priority"))
                        }
                    }
                    if importantOn.wrappedValue {
                        PDGroup(localized("Important messages"), caption: localized("The sender sets the priority (ntfy header Priority: 1–5). For important messages these rows replace the ones above.")) {
                            PDPicker(localized("Priority"), selection: Binding(get: { edit.threshold }, set: edit.useImportantPlan)) {
                                Text("High and urgent (4–5)").tag(4)
                                Text("Urgent only (5)").tag(5)
                            }
                            planRows(Binding(get: { draft.band(5) }, set: { edit.setGroup(important: true, $0) }))
                        }
                    }
                }

                if draft.popsUpSomewhere {
                    PDGroup(localized("Popup"), caption: draft.popup.card.map {
                        localized("From the \(plain(cardName($0, engine))) plugin. Its parameters decide timing; sounds come from When a message arrives.")
                    } ?? localized("Timing and sound are set in When a message arrives. The popup carries the message's own buttons, plus Copy and Open.")) {
                        PDPicker(localized("Style"), selection: cardSelection) {
                            Text("NtfyBar popup").tag("")
                            if let id = draft.popup.card?.providerId, !cardChoices.contains(where: { $0.id == id }) {
                                Text("\(id) (plugin unavailable)").tag(id)
                            }
                            ForEach(cardChoices, id: \.id) { c in Text(c.label).tag(c.id) }
                        }
                        if let card = draft.popup.card {
                            if let d = engine.dispatcher.rules.registry.descriptors[card.providerId] {
                                ForEach(d.params, id: \.key) { spec in ParamField(spec: spec, plugin: d.packageId != nil, params: cardParams, engine: engine) }
                            } else {
                                PDNothing(localized("Plugin unavailable — its settings are kept."))
                            }
                        }
                        // A card's own level/position parameters replace these, so they are not shown twice.
                        let cardKeys = Set(engine.dispatcher.rules.registry.descriptors[draft.popup.card?.providerId ?? ""]?.params.map(\.key) ?? [])
                        if !cardKeys.contains("level") {
                            PDPicker(localized("Show over"), selection: $edit.draft.popup.level) {
                                Text("Normal windows").tag(PopupSettings.Level.floating)
                                Text("Full-screen apps too").tag(PopupSettings.Level.overFullScreen)
                            }
                        }
                        if !cardKeys.contains("position") {
                            PDPicker(localized("Position"), selection: $edit.draft.popup.position) {
                                Text("Top center").tag(PopupSettings.Position.topCenter)
                                Text("Top right").tag(PopupSettings.Position.topRight)
                            }
                        }
                        if draft.popup.card == nil {
                            PDToggle(localized("Copy button"), isOn: $edit.draft.popup.showCopy)
                            PDToggle(localized("Open button (click URL)"), isOn: $edit.draft.popup.showOpen)
                        }
                    }
                }

                PDGroup(localized("Also"), caption: edit.commandOn
                    ? localized("Runs with /bin/zsh in your home folder. The message arrives in $NTFY_MESSAGE, $NTFY_TITLE, $NTFY_PRIORITY, $NTFY_TAGS, $NTFY_CLICK, $NTFY_ID, $NTFY_TIME, $NTFY_JSON and on stdin — never pasted into the command itself. Quote them (\"$NTFY_TITLE\") and don't hand them to eval or osascript -e.")
                    : localized("These run for every priority, in addition to what you see above.")) {
                    PDToggle(localized("Copy the message to the clipboard"), isOn: $edit.draft.copyToClipboard)
                    PDToggle(localized("Download attachments"), caption: localized("To \(engine.config.shownDownloadFolder), the folder in General."),
                             isOn: $edit.draft.downloadAttachments)
                    PDToggle(localized("Copy the downloaded attachment to the clipboard"), isOn: $edit.draft.copyAttachment)
                        .disabled(!draft.downloadAttachments)
                    PDToggle(localized("Run a command"), isOn: $edit.commandOn)
                    if edit.commandOn {
                        CommandField(text: Binding(get: { draft.command?.command ?? "" }, set: { edit.draft.command?.command = $0 }),
                                     prompt: "say \"$NTFY_TITLE\"", lines: 4)
                        PDStepper(localized("Time limit"), localized("\(draft.command?.timeoutSec ?? 30) s"), value: Binding(
                            get: { draft.command?.timeoutSec ?? 30 }, set: { edit.draft.command?.timeoutSec = $0 }), in: 1...600)
                        PDToggle(localized("Notify me when it fails"), isOn: Binding(
                            get: { draft.command?.notifyOnFailure ?? true }, set: { edit.draft.command?.notifyOnFailure = $0 }))
                    }
                    PDToggle(localized("Also run all this for messages missed while away"), isOn: $edit.draft.processMissed)
                }

                PDGroup(localized("Shortcuts"), caption: localized("Work anywhere on your Mac. Copy latest message copies this topic's newest message (the title when there is no text). Run command on latest message runs the command on it with /bin/zsh — the message on stdin and in $NTFY_MESSAGE, $NTFY_TITLE, $NTFY_TOPIC — and copies what it prints (60 s limit). Send clipboard to this topic publishes your clipboard's files, picture or text here.")) {
                    hotkeyRow(.copyLatest, $edit.draft.copyLatestHotkey)
                    hotkeyRow(.runLatest, $edit.draft.runLatestHotkey)
                    if draft.runLatestHotkey != nil || draft.runLatestCommand?.isEmpty == false {
                        CommandField(text: Binding(get: { draft.runLatestCommand ?? "" }, set: { edit.draft.runLatestCommand = $0 }), prompt: "~/bin/find-code")
                    }
                    hotkeyRow(.sendClipboard, $edit.draft.sendClipboardHotkey)
                }

                let rules = edit.isNew ? [] : rulesTouching(draft.id, engine)
                if !rules.isEmpty {
                    PDGroup(localized("Rules that also apply"), caption: localized("Rules are exceptions: when a message matches, they add to this plan — or, marked Instead, replace it for that message. Edit them in Rules.")) {
                        ForEach(rules) { rule in
                            PDLine(rule.shownName, strong: true) {
                                HStack(spacing: 6) {
                                    if rule.skipTopicDefaults { PDPill(localized("Instead"), symbol: "arrow.triangle.swap", role: .turn) } else { PDPill(localized("Also"), symbol: "plus", role: .quiet) }
                                    if !rule.enabled { PDPill(localized("Off"), symbol: "pause.fill", role: .quiet) }
                                }
                            }
                        }
                    }
                }

                TopicHistorySettings(engine: engine, edit: edit)
            }
            // Discard Edit leaves no room beside the buttons: what the bar says goes above them.
            let above = !edit.isNew && !edit.isClean
            if above, !(edit.problem + edit.busy + edit.done).isEmpty {
                Group { if !edit.problem.isEmpty { PDProblem(edit.problem) } else if !edit.busy.isEmpty { busyNote } else { PDDone(edit.done) } }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 8)
            }
            PDSaveBar(problem: above ? "" : edit.problem, done: above ? "" : edit.done) {
                if !above, !edit.busy.isEmpty { busyNote }
                if let onRemove { Button("Remove Topic…", role: .destructive, action: onRemove).pdButton(tip: localized("Stop listening to this topic")) }
                Button("Send Test Message", action: sendTest)
                    .pdButton(tip: localized("Publishes to this topic. NtfyBar ignores its own messages, so it shows on your other devices, not here.")).disabled(edit.isNew)
                if let onCancel { CancelNew(tip: localized("Don't add this topic (Esc)"), action: onCancel) } else { DiscardEdit(edit: edit) { edit.say() } }
                Button("Save", action: save).keyboardShortcut(.defaultAction).pdButton(.filled, tip: localized("Save this topic (↩)"))
            }
        }
        .onExitCommand(perform: onCancel)  // Escape while typing in a field never reaches the button
        .onChange(of: edit.commandOn) { _, on in
            if on && draft.command == nil { edit.draft.command = CommandSettings(command: "") }
            if !on { edit.draft.command = nil }
        }
        .alert("Replace the five rows?", isPresented: $confirmSimplify) {
            Button("Replace") { edit.useImportantPlan(4) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Priorities 3, 2 and 1 will use the Default row; 5 and 4 will use the Urgent row. Nothing is saved until you click Save.")
        }
    }

    private var busyNote: some View { Text(edit.busy).font(PDType.font(13)).foregroundStyle(Theme.look.secondaryInk) }

    @ViewBuilder private func muteRow(_ saved: TopicConfig) -> some View {
        let now = Date()
        if let until = saved.mutedUntil, saved.isMuted(at: now) {
            let time = MuteTime.words(until, now: now)
            PDLine(localized("Mute for a while"), caption: localized("Muted \(time).")) {
                Button("Unmute") { engine.mute(saved.id, until: nil) }
                    .pdButton(small: true, tip: localized("Notifications from this topic again"))
            }
        } else {
            PDLine(localized("Mute for a while"), caption: localized("No notifications from this topic. Its messages still come in.")) {
                Menu("Mute") {
                    ForEach(MuteTime.allCases, id: \.self) { time in
                        Button(time.title(now)) { engine.mute(saved.id, until: time.until(Date())) }
                    }
                }
                .menuStyle(.button).pdButton(small: true, tip: localized("No notifications from this topic for a while")).fixedSize()
            }
        }
    }

    /// A plugin's name in a caption, which reads Markdown: no links or styles of its own.
    private func plain(_ name: String) -> String { name.replacing(#/[\\`*_\[\]<>~]/#) { "\\" + $0.output } }

    /// A shortcut row, plus why it isn't active: the live state while it shows what is saved, else
    /// what Save would refuse (e.g. a combo another topic or shortcut already uses), right after recording.
    @ViewBuilder private func hotkeyRow(_ action: HotkeyAction, _ text: Binding<String?>) -> some View {
        let slot = HotkeySlot(topicId: draft.id, action: action)
        let saved = engine.config.topic(draft.id)?.hotkey(action) == text.wrappedValue
        // A saved row can still clash with a combo just recorded on another row: fall back to the draft plan.
        PDLine(action.title, problem: (saved ? model.hotkeys.problems[slot] : nil) ?? draftHotkeyPlan.problems[slot] ?? "") {
            HotkeyRecorder(text: text, hotkeys: model.hotkeys)
        }
    }

    /// Checked as if this topic came last, so a combo another topic already has is reported for this one.
    private var draftHotkeyPlan: HotkeyPlan {
        var check = engine.config
        check.topics.removeAll { $0.id == draft.id }
        check.topics.append(draft)
        return HotkeyPlan(config: check)
    }

    private var importantOn: Binding<Bool> {
        Binding(get: { if case .important = mode { true } else { false } }, set: { on in
            if on {
                edit.mode = .important(minPriority: 4)
                // The 1.3 urgent default, as one group: stays, Basso unless the plan already has a sound.
                var b = draft.band(3)
                b.timeoutSec = 0
                b.sound = b.sound ?? "Basso"
                edit.setGroup(important: true, b)
            } else {
                edit.mode = .same
                edit.setGroup(important: false, draft.band(3))
            }
        })
    }

    /// Show, Close the popup after, Sound — for the base plan or the important one.
    @ViewBuilder
    private func planRows(_ band: Binding<AlertBand>) -> some View {
        PDPicker(localized("Show"), selection: band.show) { showItems }
        if band.wrappedValue.showsPopup && draft.popup.card == nil {  // a card decides its own timing
            PDPicker(localized("Close the popup after"), selection: band.timeoutSec) { timeoutItems(band.wrappedValue.timeoutSec) }
        }
        PDPicker(localized("Sound"), selection: band.sound) { soundItems(band.wrappedValue.sound) }
    }

    @ViewBuilder
    private var showItems: some View {
        Text("Nothing").tag(AlertBand.Show.nothing)
        Text("A macOS notification").tag(AlertBand.Show.notification)
        Text("NtfyBar's popup").tag(AlertBand.Show.popup)
        Text("Notification and popup").tag(AlertBand.Show.both)
    }

    private func timeoutItems(_ current: Int) -> some View {
        ForEach(Self.timeouts.contains(current) ? Self.timeouts : Self.timeouts + [current], id: \.self) { Text(durationLabel($0)).tag($0) }
    }

    @ViewBuilder
    private func soundItems(_ current: String?) -> some View {
        Text("None").tag(String?.none)
        if let current, !Self.sounds.contains(current) { Text(current).tag(String?.some(current)) }
        ForEach(Self.sounds, id: \.self) { Text($0).tag(String?.some($0)) }
    }

    /// One row of the Custom per priority table: what you see, when a popup closes, which sound.
    private func bandRow(_ p: Int) -> some View {
        let band = Binding(get: { draft.band(p) }, set: { edit.draft.alerts[String(p)] = $0 })
        return PDLine("\(PopupContent.priorityInfo(p).word) · \(p)") {
            HStack(spacing: 8) {
                Picker("Show", selection: band.show) { showItems }
                    .labelsHidden().frame(width: 190, alignment: .trailing)
                Picker("Close after", selection: band.timeoutSec) { timeoutItems(band.wrappedValue.timeoutSec) }
                    .labelsHidden().frame(width: 110, alignment: .trailing)
                    .disabled(!band.wrappedValue.showsPopup || draft.popup.card != nil)  // a card decides its own timing
                Picker("Sound", selection: band.sound) { soundItems(band.wrappedValue.sound) }
                    .labelsHidden().frame(width: 120, alignment: .trailing)
            }
        }
        .help("Priority as the sender set it (ntfy header Priority: 1–5).")
    }

    /// Plugin cards on offer: actions of active plugins that declare a popup.
    private var cardChoices: [(id: String, label: String)] {
        engine.pluginPackages.filter { $0.state == .active }.flatMap { pkg -> [(id: String, label: String)] in
            guard let m = pkg.manifest, m.popup != nil else { return [] }
            return m.providers.filter { $0.kind == "action" }.map { (id: $0.id, label: "\(localizedPlugin(m.name)) · \(localizedPlugin($0.name))") }
        }
    }

    private var cardSelection: Binding<String> {
        Binding(get: { draft.popup.card?.providerId ?? "" },
                set: { id in
                    guard id != draft.popup.card?.providerId ?? "" else { return }
                    edit.draft.popup.card = id.isEmpty ? nil : PluginCard(providerId: id)
                })
    }

    private var cardParams: Binding<Params> {
        Binding(get: { draft.popup.card?.params ?? [:] }, set: { edit.draft.popup.card?.params = $0 })
    }

    private func permissionBinding(_ key: WritableKeyPath<TopicConfig, String?>) -> Binding<Bool> {
        Binding(get: { edit.commandPermission(key, config: engine.config) },
                set: { edit.setCommandPermission(key, on: $0, config: engine.config) })
    }

    func save() {
        func normalized(_ draft: TopicConfig) -> TopicConfig {
            var topic = draft
            topic.topic = topic.topic.trimmingCharacters(in: .whitespacesAndNewlines)
            topic.label = topic.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if topic.command?.command.trimmingCharacters(in: .whitespaces).isEmpty == true { topic.command = nil }
            topic.runLatestCommand = topic.runLatestCommand?.trimmingCharacters(in: .whitespacesAndNewlines)
            if topic.runLatestCommand?.isEmpty == true { topic.runLatestCommand = nil }
            for (key, band) in topic.alerts {
                topic.alerts[key]?.timeoutSec = max(0, band.timeoutSec)
                if band.sound?.isEmpty == true { topic.alerts[key]?.sound = nil }
            }
            return topic
        }
        var topic = normalized(draft)
        let savedRetention = engine.config.topic(topic.id)?.retention
        var permissionsCleared = false
        do {
            try engine.update { c in
                let index = c.topics.firstIndex { $0.id == topic.id }
                if let index {
                    let present = c.topics[index]
                    topic = try SettingsEdits.Kept<TopicEdit>.merge(topic, basedOn: normalized(edit.base), into: present)
                    (topic.mutedUntil, topic.inPanel) = (present.mutedUntil, present.inPanel)
                }
                guard TopicConfig.isValidTopicName(topic.topic) else { throw TopicEdit.ValidationError(message: localized("Topic: 1–64 letters, digits, - or _.")) }
                guard !topic.label.isEmpty else { throw TopicEdit.ValidationError(message: localized("Give the topic a label.")) }
                guard !c.topics.contains(where: { $0.id != topic.id && $0.serverId == topic.serverId && $0.topic == topic.topic }) else {
                    throw TopicEdit.ValidationError(message: localized("You already subscribe to this topic on this server."))
                }
                permissionsCleared = TopicEdit.clearStaleCommandPermissions(&topic, config: c)
                var check = c
                check.topics.removeAll { $0.id == topic.id }
                check.topics.append(topic)
                let plan = HotkeyPlan(config: check)
                if let problem = HotkeyAction.allCases.compactMap({ plan.problems[HotkeySlot(topicId: topic.id, action: $0)] }).first {
                    throw TopicEdit.ValidationError(message: problem)
                }
                if let index { c.topics[index] = topic } else { c.topics.append(topic) }
            }
        } catch let error as TopicEdit.ValidationError {
            edit.say(problem: error.message)
            return
        } catch {
            edit.say(problem: localized("Couldn't save the topic."))
            return
        }
        if topic.retention != savedRetention { engine.applyRetention(topicId: topic.id) }
        let custom = edit.mode == .custom
        edit.follow(topic)
        if custom { edit.mode = .custom }  // the table stays open, also when its rows are alike
        edit.say(done: permissionsCleared ? localized("Saved. Command permissions were turned off.") : localized("Saved"))
        onDone(topic.id)
    }

    private func sendTest() {
        edit.say(busy: localized("Sending…"))
        let req = PublishRequest(topicId: draft.id, title: "NtfyBar test", message: "Test message from NtfyBar Settings.", priority: 3,
                                 tags: ["white_check_mark"])
        Task { @MainActor in
            do {
                try await engine.publish(req, rateKey: "test")
                edit.say(done: localized("Sent"))
            } catch {
                edit.say(problem: localized("Couldn't send: \((error as? PublishError)?.reason ?? error.localizedDescription)"))
            }
        }
    }
}

enum TopicHistoryRetention {
    static let daysRange = 1...365

    static func digits(_ text: String) -> String { text.filter { ("0"..."9").contains($0) && $0.isASCII } }

    static func days(_ digits: String) -> Int? {
        guard !digits.isEmpty else { return nil }
        let significant = digits.drop(while: { $0 == "0" })
        if significant.isEmpty { return daysRange.lowerBound }
        return min(Int(significant) ?? daysRange.upperBound, daysRange.upperBound)
    }

    static func warning(saved: Retention?, draft: Retention, count: () -> Int?) -> String? {
        guard let saved, draft.days < saved.days || draft.count < saved.count else { return nil }
        switch count() {
        case nil: return localized("Saving may delete older messages from this Mac.")
        case 0: return nil
        case 1: return localized("Saving deletes 1 message from this Mac.")
        case let total?: return localized("Saving deletes \(total) messages from this Mac.")
        }
    }
}

struct TopicHistorySettings: View {
    let engine: Engine
    @Bindable var edit: TopicEdit
    @State private var typed: String?
    @FocusState private var typing: Bool

    private var days: Int { edit.draft.retention.days }
    private var number: Binding<String> {
        Binding(get: { typed ?? String(days) }, set: { text in
            let digits = TopicHistoryRetention.digits(text)
            typed = digits
            if let value = TopicHistoryRetention.days(digits) { edit.draft.retention.days = value }
        })
    }

    private var stepper: Binding<Int> {
        Binding(get: { min(max(days, 1), 365) }, set: { value in
            typed = nil
            edit.draft.retention.days = value
        })
    }

    var body: some View {
        let retention = edit.draft.retention
        PDGroup(localized("History"), caption: localized("NtfyBar keeps its own notices as long as the topic that keeps messages the longest.")) {
            PDStepper(localized("Keep the last"), localized("\(retention.count) messages"), value: $edit.draft.retention.count, in: 10...10_000, step: 50)
            PDLine(localized("…for at most")) {
                HStack(spacing: 6) {
                    TextField("Days to keep messages", text: number).labelsHidden().monospacedDigit().multilineTextAlignment(.trailing)
                        .pdField(width: 60).focused($typing)
                        .onSubmit { typed = nil; typing = false }
                        .onChange(of: typing) { if !typing { typed = nil } }
                        .onChange(of: days) {
                            if let typed, TopicHistoryRetention.days(typed) != days { self.typed = nil }
                        }
                    Text(days == 1 ? localized("day") : localized("days"))
                    Stepper("Days to keep messages", value: stepper, in: TopicHistoryRetention.daysRange)
                        .labelsHidden().accessibilityValue(String(days))
                }
            }
            if let warning = TopicHistoryRetention.warning(saved: edit.isNew ? nil : engine.config.topic(edit.draft.id)?.retention, draft: retention, count: {
                _ = engine.historyChanges
                return engine.history.purgeCount(topicId: edit.draft.id, keep: retention.count, days: retention.days)
            }) {
                Text(verbatim: warning).font(PDType.meta).foregroundStyle(Theme.look.tone(.fix).ink)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, PDSpace.inner).padding(.vertical, 6)
            }
        }
    }
}

/// Click, then press the shortcut; Esc cancels. Shows it as ⌃⌥⇧⌘S, the x clears it.
private struct HotkeyRecorder: View {
    @Binding var text: String?
    let hotkeys: GlobalHotkeys
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 4) {
            Button(recording ? localized("Type the shortcut…") : text.map { Hotkey($0)?.symbols ?? $0 } ?? localized("Record Shortcut")) {
                recording ? stop() : start()
            }
            .pdButton(small: true, tip: recording ? localized("Press the keys, or Esc to cancel") : localized("Click, then press the keys"))
            if text != nil, !recording {
                Button { text = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(Theme.look.secondaryInk)
                    .help("Clear shortcut").accessibilityLabel("Clear shortcut")
            }
        }
        .onDisappear(perform: stop)
        // Closing the window keeps its pages: a recording left on would keep every shortcut off.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { if SettingsWindow.owns($0.object) { stop() } }
    }

    private func start() {
        recording = true
        hotkeys.setSuspended(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }  // Esc
            let f = event.modifierFlags
            var m: Hotkey.Modifiers = []
            if f.contains(.control) { m.insert(.control) }
            if f.contains(.option) { m.insert(.option) }
            if f.contains(.shift) { m.insert(.shift) }
            if f.contains(.command) { m.insert(.command) }
            if let hotkey = Hotkey(keyCode: Int(event.keyCode), modifiers: m) {
                text = hotkey.text
                stop()
            } else {
                NSSound.beep()  // needs ⌃, ⌥ or ⌘, and a letter, digit, F-key or Space
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording {
            recording = false
            hotkeys.setSuspended(false)
        }
    }
}

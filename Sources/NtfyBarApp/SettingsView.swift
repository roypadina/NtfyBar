import NtfyBarCore
import PadinaDesignSystem
import SwiftUI
import UserNotifications

/// Immediate-save binding into the config (toggles, pickers).
@MainActor
func configBinding<T>(_ engine: Engine, _ path: WritableKeyPath<Config, T>) -> Binding<T> {
    Binding(get: { engine.config[keyPath: path] },
            set: { value in try? engine.update { $0[keyPath: path] = value } })
}

struct GeneralTab: View {
    let model: AppModel
    let engine: Engine
    @ObservedObject var notifier: Notifier
    @State private var start = ""
    @State private var end = ""
    @State private var usageData = UsageData.enabled

    var body: some View {
        Form {
            Section("Startup") {
                LaunchAtLoginToggle()
            }
            Section {
                Picker("Clicking the bell opens", selection: configBinding(engine, \.bellOpens)) {
                    Text("Panel").tag(BellOpens.panel)
                    Text("Menu").tag(BellOpens.menu)
                }
                if !engine.config.topics.isEmpty { PanelTopicsRow(engine: engine) }
            } header: {
                Text("Menu bar")
            } footer: {
                FormFooter("Panel lists your recent messages. A right click or Control-click on the bell opens the other one. A topic left out of the panel isn't counted on the bell either; its popups and History stay.")
            }
            Section("Guide") {
                Button("NtfyBar Guide") { GuideWindow.showTour() }
                    .help("A short tour of topics, popups, shortcuts, rules and History")
            }
            Section("Notifications") {
                LabeledContent("macOS notifications") {
                    HStack {
                        permissionStatus
                        if notifier.isAvailable {
                            Button("Open System Settings…") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                            }
                        }
                    }
                }
                LabeledContent("Pause notifications") {
                    if let until = engine.config.pausedUntil, until > Date() {
                        HStack {
                            Text(until == .distantFuture ? "Until resumed" : "Until \(until.formatted(date: .omitted, time: .shortened))")
                                .foregroundStyle(Theme.look.secondaryInk)
                            Button("Resume") { model.pause(until: nil) }
                        }
                    } else {
                        Menu("Pause…") {
                            Button("For 15 Minutes") { model.pause(until: Date().addingTimeInterval(15 * 60)) }
                            Button("For 1 Hour") { model.pause(until: Date().addingTimeInterval(3600)) }
                            Button("Until Resumed") { model.pause(until: .distantFuture) }
                        }
                        .fixedSize()
                    }
                }
            }
            PopupStyleSection(styles: configBinding(engine, \.alertStyles), groupRows: configBinding(engine, \.groupRows)) {
                PopupPanel.showPreview($0, styles: engine.config.alertStyles)
            }
            Section {
                Toggle("Cap the priority of messages NtfyBar sends", isOn: configBinding(engine, \.quietHours.enabled))
                LabeledContent("Hours") {
                    HStack(spacing: 6) {
                        TextField("Start", text: $start, prompt: Text("20:00")).labelsHidden().textFieldStyle(.roundedBorder)
                            .frame(width: 64).multilineTextAlignment(.center)
                        Text("to").foregroundStyle(Theme.look.secondaryInk)
                        TextField("End", text: $end, prompt: Text("09:00")).labelsHidden().textFieldStyle(.roundedBorder)
                            .frame(width: 64).multilineTextAlignment(.center)
                    }
                }
                if !validTimes {
                    Label("Use 24-hour HH:MM, for example 20:00. Not saved yet.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.look.tone(.fix).ink)
                }
                Picker("Highest priority during quiet hours", selection: configBinding(engine, \.quietHours.maxPriority)) {
                    ForEach(1...5, id: \.self) { p in Text(PopupContent.priorityInfo(p).word).tag(p) }
                }
            } header: {
                Text("Quiet hours for sending")
            } footer: {
                FormFooter("Only for messages NtfyBar sends — rules, plugins, Publish and test messages — so nobody's phone rings at night. Incoming messages are not affected: use Pause, or give the topic a quieter plan. Times are 24-hour HH:MM.",
                           warning: !validTimes)
            }
            if !UsageData.endpoint().isEmpty {  // builds without a relay send nothing, so no switch either
                Section {
                    Toggle("Share anonymous usage data", isOn: $usageData)
                        .onChange(of: usageData) { _, on in UsageData.enabled = on }
                } header: {
                    Text("Usage Data")
                } footer: {
                    FormFooter("Once a day: app version, macOS version, how the app was installed, its update settings, which features are on, counts such as notifications shown, launches and Settings opened, and which of my other apps are installed, with a random ID that isn't tied to you or your Mac. Never topics, servers, messages or rules. Turning this off deletes the ID.")
                }
            }
            Section("Files") {
                HStack {
                    Button("Edit Config File…") { NSWorkspace.shared.open(engine.store.configURL) }
                    Button("Edit Rules File…") { model.openRulesFile() }
                    Button("Reload Files") { engine.reloadFromDisk() }
                    Button("Show Data Folder") { NSWorkspace.shared.activateFileViewerSelecting([engine.store.configURL]) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            start = engine.config.quietHours.start
            end = engine.config.quietHours.end
            usageData = UsageData.enabled
            notifier.refreshAuthorization()
        }
        // Re-show an open preview with the new choice, in the case it was showing.
        .onChange(of: engine.config.alertStyles) { _, styles in
            if PopupPanel.isPreviewShowing { PopupPanel.showPreview(PopupPanel.lastPreview, styles: styles) }
        }
        .onChange(of: start) { _, _ in saveQuietHours() }
        .onChange(of: end) { _, _ in saveQuietHours() }
    }

    /// Full HH:MM only, so typing "20:05" never saves the half-typed "20:0".
    private var validTimes: Bool { [start, end].allSatisfy { $0.count == 5 && QuietHours.isValidTime($0) } }

    /// Saves as soon as both times are valid (no Save button); skips the no-op write from onAppear.
    private func saveQuietHours() {
        guard validTimes, start != engine.config.quietHours.start || end != engine.config.quietHours.end else { return }
        try? engine.update {
            $0.quietHours.start = start
            $0.quietHours.end = end
        }
    }

    @ViewBuilder private var permissionStatus: some View {
        if !notifier.isAvailable {
            Text("Unavailable (not running as an app bundle)").foregroundStyle(Theme.look.secondaryInk)
        } else {
            switch notifier.authorization {
            case .authorized, .provisional: Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.look.tone(.ready).ink)
            case .denied: Label("Off", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.look.tone(.turn).ink)
            default: Text("Not decided yet").foregroundStyle(Theme.look.secondaryInk)
            }
        }
    }
}

struct ServersTab: View {
    let engine: Engine
    @State private var selection: UUID?
    @State private var draft: ServerConfig?
    @State private var confirmRemove = false

    var body: some View {
        HStack(spacing: 0) {
            SidebarPane(selection: $selection, onAdd: { draft = ServerConfig(url: "https://"); selection = nil }, onRemove: { confirmRemove = true },
                        removeDisabled: selection == nil || engine.config.topics.contains { $0.serverId == selection },
                        removeHelp: "A server still used by a topic can't be removed") {
                ForEach(engine.config.servers) { s in
                    SidebarRow(icon: "server.rack", title: ServerConfig.validatedURL(s.url)?.host() ?? "Invalid URL", subtitle: authKind(s.auth))
                        .pdListSelection(selection == s.id).tag(s.id)
                }
            } extraButtons: { EmptyView() }
            Divider()
            if let draft {
                ServerEditor(engine: engine, draft: draft, isNew: true) { saved in
                    self.draft = nil
                    selection = saved
                }
                .id("new")
            } else if let id = selection, let server = engine.config.server(id) {
                ServerEditor(engine: engine, draft: server, isNew: false, onRemove: { confirmRemove = true }) { _ in }.id(id)
            } else {
                EmptyPane(icon: "server.rack", title: "Select a server", text: "Add your own ntfy server with +. ntfy.sh is built in.")
            }
        }
        .onAppear { if selection == nil { selection = engine.config.servers.first?.id } }
        .alert("Remove this server?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its address and sign-in details are deleted from NtfyBar.")
        }
    }

    private func authKind(_ auth: ServerAuth) -> String {
        switch auth {
        case .none: "No sign-in"
        case .basic: "Username and password"
        case .token: "Access token"
        }
    }

    private func remove() {
        guard let id = selection else { return }
        try? engine.update { $0.servers.removeAll { $0.id == id } }
        selection = engine.config.servers.first?.id
    }
}

struct ServerEditor: View {
    let engine: Engine
    @State var draft: ServerConfig
    let isNew: Bool
    var onRemove: (() -> Void)? = nil
    let onDone: (UUID?) -> Void
    @State private var authType = "none"
    @State private var user = ""
    @State private var pass = ""
    @State private var token = ""
    @State private var error: String?

    var body: some View {
        EditorPane {
            Form {
                Section {
                    TextField("URL", text: $draft.url, prompt: Text("https://ntfy.sh"))
                    Picker("Sign-in", selection: $authType) {
                        Text("None").tag("none")
                        Text("Username and password").tag("basic")
                        Text("Access token").tag("token")
                    }
                    if authType == "basic" {
                        TextField("Username", text: $user)
                        SecureField("Password", text: $pass)
                    } else if authType == "token" {
                        SecureField("Token", text: $token, prompt: Text("tk_…"))
                    }
                    if authType != "none", draft.url.lowercased().hasPrefix("http://") {
                        Label("Plain http sends these credentials unencrypted.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Theme.look.tone(.turn).ink)
                    }
                } header: {
                    Text("Server")
                } footer: {
                    FormFooter("Credentials are stored in NtfyBar's config file (readable only by you). Redirects are never followed — enter the server's final URL.")
                }
            }
            .formStyle(.grouped)
        } leading: {
            if onRemove != nil {
                let inUse = engine.config.topics.contains { $0.serverId == draft.id }
                Button("Remove Server…", role: .destructive) { onRemove?() }
                    .disabled(inUse)
                    .help(inUse ? "Remove or move its topics first" : "")
            }
        } trailing: {
            if let error { Text(error).foregroundStyle(Theme.look.tone(.fix).ink).lineLimit(1) }
            Button("Save", action: save).keyboardShortcut(.defaultAction)
        }
        .onAppear {
            switch draft.auth {
            case .none: authType = "none"
            case let .basic(u, p): authType = "basic"; user = u; pass = p
            case let .token(t): authType = "token"; token = t
            }
        }
    }

    private func save() {
        guard let url = ServerConfig.validatedURL(draft.url) else {
            error = "Enter an http(s) URL without user name, query or #fragment."
            return
        }
        draft.url = url.absoluteString
        draft.auth = authType == "basic" ? .basic(user: user, pass: pass) : authType == "token" ? .token(token) : .none
        let server = draft
        try? engine.update { c in
            if let i = c.servers.firstIndex(where: { $0.id == server.id }) { c.servers[i] = server } else { c.servers.append(server) }
        }
        error = nil
        onDone(server.id)
    }
}

struct AboutTab: View {
    private let info = Bundle.main.infoDictionary ?? [:]

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
            Text("NtfyBar").font(PDType.sentence).foregroundStyle(Theme.look.ink)
            Text("Version \(info["CFBundleShortVersionString"] as? String ?? "dev") (\(info["CFBundleVersion"] as? String ?? "dev"))")
                .foregroundStyle(Theme.look.secondaryInk)
            Button("Check for Updates…") { Updates.check() }.pdButton(tip: "Look for a newer version")
            HStack {
                Button("About NtfyBar…") { AboutWindow.show() }.pdButton(tip: "Who made it, and links")
                Button("Welcome Guide…") { WelcomeWindow.show() }.pdButton(tip: "The first-launch window again")
                Button("NtfyBar Guide") { GuideWindow.showTour() }
                    .pdButton(tip: "A short tour of topics, popups, shortcuts, rules and History")
                Button("Support on Ko-fi ☕") { NSWorkspace.shared.open(NtfyBarApp.koFiURL) }.pdButton(.filled, tip: "Open Ko-fi in the browser")
            }
            .padding(.top, 4)
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Settings › General › Popup style: one style per priority case, each with Preview, and Restore Defaults.
/// Takes a binding, not the engine, so tests and Guide pictures never touch the real config.
struct PopupStyleSection: View {
    @Binding var styles: [PopupUrgency: AlertStyle]
    var groupRows: Binding<GroupRows> = .constant(.clickToExpand)
    var preview: (PopupUrgency) -> Void = { _ in }

    var body: some View {
        Section {
            ForEach(PopupUrgency.allCases, id: \.self) { u in
                LabeledContent(Self.label(u)) {
                    HStack(spacing: 8) {
                        Picker(Self.label(u), selection: Binding(get: { styles[u] ?? u.defaultStyle }, set: { styles[u] = $0 })) {
                            ForEach(AlertStyle.allCases, id: \.self) { Text(Self.name($0)).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Button("Preview") { preview(u) }
                            .help("Show a sample \(Self.label(u).lowercased()) popup")
                    }
                }
            }
            Picker("Messages in a group", selection: groupRows) {
                Text("Click to expand").tag(GroupRows.clickToExpand)
                Text("Always expanded").tag(GroupRows.alwaysExpanded)
            }
            .help("When several popups arrive together they share one panel, one row each")
            HStack {
                Spacer()
                Button("Restore Defaults") {
                    styles = [:]
                    groupRows.wrappedValue = .clickToExpand
                }
                .disabled(groupRows.wrappedValue == .clickToExpand
                          && PopupUrgency.allCases.allSatisfy { (styles[$0] ?? $0.defaultStyle) == $0.defaultStyle })
            }
        } header: {
            Text("Popup style")
        } footer: {
            FormFooter("Thread gathers messages in one panel of chat bubbles, grouped by topic. Hairline is a flat card. Capsule is a one-line pill and Island a small tab under the menu bar; both stay small until you point at or click them. Several popups at once share one panel, a row each: click a row to open it, or set Messages in a group to Always expanded. Popups without a priority, like a plugin's, follow their colour: warning counts as High, critical as Urgent.")
        }
    }

    static func label(_ u: PopupUrgency) -> String {
        switch u {
        case .low: "Low and min priority"
        case .normal: "Default priority"
        case .high: "High priority"
        case .urgent: "Urgent priority"
        }
    }

    static func name(_ style: AlertStyle) -> String {
        switch style {
        case .hairline: "Hairline"
        case .capsule: "Capsule"
        case .island: "Island"
        case .thread: "Thread"
        }
    }
}


/// Which topics the bell's panel lists. A popover, not a menu: it stays open while several are picked.
private struct PanelTopicsRow: View {
    let engine: Engine
    @State private var choosing = false

    var body: some View {
        let topics = engine.config.topics, shown = topics.count { $0.inPanel }
        LabeledContent("Topics in the panel") {
            Button(shown == topics.count ? "All Topics…" : "\(shown) of \(topics.count)…") { choosing = true }
                .help("Choose the topics the bell's panel lists")
                .popover(isPresented: $choosing, arrowEdge: .bottom) { PanelTopicsList(engine: engine) }
        }
    }
}

struct PanelTopicsList: View {
    let engine: Engine

    var body: some View {
        let topics = engine.config.topics
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(topics) { t in
                        Toggle(t.displayLabel, isOn: Binding(get: { t.inPanel }, set: { on in set { if $0.id == t.id { $0.inPanel = on } } })).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: min(CGFloat(topics.count) * 25, 320))
            Divider()
            HStack {
                Button("Select All") { set { $0.inPanel = true } }.disabled(topics.allSatisfy(\.inPanel))
                Button("Select None") { set { $0.inPanel = false } }.disabled(!topics.contains(where: \.inPanel))
            }
        }
        .toggleStyle(.checkbox)
        .padding(14).frame(width: 260)
    }

    private func set(_ change: (inout TopicConfig) -> Void) {
        try? engine.update { c in for i in c.topics.indices { change(&c.topics[i]) } }
    }
}

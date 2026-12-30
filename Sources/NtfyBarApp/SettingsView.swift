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
    let edits: SettingsEdits
    @State private var start = ""
    @State private var end = ""
    @State private var usageData = UsageData.enabled
    @State private var logProblem = ""
    @State private var exportingLog = false

    var body: some View {
        PDPane {
            PDGroup(localized("Startup")) { LaunchAtLoginToggle().id(edits.commandSystemChanges) }
            PDGroup(localized("Menu bar"), caption: localized("Panel lists your recent messages. A right click or Control-click on the bell opens the other one. A topic left out of the panel isn't counted on the bell either; its popups and History stay.")) {
                PDPicker(localized("Clicking the bell opens"), selection: configBinding(engine, \.bellOpens)) {
                    Text("Panel").tag(BellOpens.panel)
                    Text("Menu").tag(BellOpens.menu)
                }
                if !engine.config.topics.isEmpty { PanelTopicsRow(engine: engine) }
            }
            PDGroup(localized("Guide")) {
                PDBlock {
                    Button("NtfyBar Guide") { GuideWindow.showTour() }
                        .pdButton(small: true, tip: localized("A short tour of topics, popups, shortcuts, rules and History"))
                }
            }
            PDGroup(localized("Notifications")) {
                PDLine(localized("macOS notifications")) {
                    HStack(spacing: PDSpace.gap) {
                        permissionStatus
                        if notifier.isAvailable {
                            Button("Open System Settings…") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                            }
                            .pdButton(small: true, tip: localized("Allow or stop NtfyBar's notifications there"))
                        }
                    }
                }
                PDLine(localized("Pause notifications")) {
                    if let until = engine.config.pausedUntil, until > Date() {
                        HStack(spacing: PDSpace.gap) {
                            Text(until == .distantFuture ? "Until resumed" : "Until \(until.formatted(date: .omitted, time: .shortened))")
                                .foregroundStyle(Theme.look.secondaryInk)
                            Button("Resume") { model.pause(until: nil) }.pdButton(small: true, tip: localized("Show notifications and popups again"))
                        }
                    } else {
                        Menu("Pause…") {
                            Button("For 15 Minutes") { model.pause(until: Date().addingTimeInterval(15 * 60)) }
                            Button("For 1 Hour") { model.pause(until: Date().addingTimeInterval(3600)) }
                            Button("Until Resumed") { model.pause(until: .distantFuture) }
                        }
                        .menuStyle(.button).pdButton(small: true, tip: localized("No notifications or popups for a while")).fixedSize()
                    }
                }
            }
            PopupStyleSection(styles: configBinding(engine, \.alertStyles), groupRows: configBinding(engine, \.groupRows)) {
                PopupPanel.showPreview($0, styles: engine.config.alertStyles)
            }
            PDGroup(localized("Quiet hours for sending"), caption: localized("Only for messages NtfyBar sends — rules, plugins, Publish and test messages — so nobody's phone rings at night. Incoming messages are not affected: use Pause, or give the topic a quieter plan. Times are 24-hour HH:MM.")) {
                PDToggle(localized("Cap the priority of messages NtfyBar sends"), isOn: configBinding(engine, \.quietHours.enabled))
                PDLine(localized("Hours"), problem: validTimes ? "" : localized("Use 24-hour HH:MM, for example 20:00. Not saved yet.")) {
                    HStack(spacing: 6) {
                        TextField("Start", text: Binding(get: { start }, set: { start = $0; saveQuietHours() }), prompt: example("20:00")).labelsHidden().multilineTextAlignment(.center).pdField(width: 64)
                        Text("to").foregroundStyle(Theme.look.secondaryInk)
                        TextField("End", text: Binding(get: { end }, set: { end = $0; saveQuietHours() }), prompt: example("09:00")).labelsHidden().multilineTextAlignment(.center).pdField(width: 64)
                    }
                }
                PDPicker(localized("Highest priority during quiet hours"), selection: configBinding(engine, \.quietHours.maxPriority)) {
                    ForEach(1...5, id: \.self) { p in Text(PopupContent.priorityInfo(p).word).tag(p) }
                }
            }
            SendingSettings(model: model, edits: edits)
            CommandLineSettingsGroup(engine: engine, edits: edits)
            ReceivedFilesSettings(model: model, engine: engine)
            if !UsageData.endpoint().isEmpty {  // builds without a relay send nothing, so no switch either
                PDGroup(localized("Usage Data"), caption: localized("Once a day: app version, macOS version, how the app was installed, its update settings, which features are on, counts such as notifications shown, launches and Settings opened, and which of my other apps are installed, with a random ID that isn't tied to you or your Mac. Never topics, servers, messages or rules. Turning this off deletes the ID.")) {
                    PDToggle(localized("Share anonymous usage data"), isOn: Binding(get: { usageData }, set: {
                        UsageData.enabled = $0
                        usageData = UsageData.enabled
                    }))
                }
            }
            PDGroup(localized("Files")) {
                PDBlock {
                    HStack(spacing: PDSpace.gap) {
                        Button("Edit Config File…") { NSWorkspace.shared.open(engine.store.configURL) }.pdButton(small: true, tip: localized("Open config.json in your editor"))
                        Button("Edit Rules File…") { model.openRulesFile() }.pdButton(small: true, tip: localized("Open rules.json in your editor"))
                        Button("Reload Files") { engine.reloadFromDisk() }.pdButton(small: true, tip: localized("Read both files again"))
                        Button("Show Data Folder") { NSWorkspace.shared.activateFileViewerSelecting([engine.store.configURL]) }
                            .pdButton(small: true, tip: localized("Show it in Finder"))
                        Button("Show Log", action: showLog)
                            .pdButton(small: true, tip: localized("What NtfyBar did since it started. Read it before you share it"))
                            .disabled(exportingLog)
                    }
                }
                if !logProblem.isEmpty { PDBlock { PDProblem(logProblem) } }
            }
        }
        .onOpen(edits) {
            start = engine.config.quietHours.start
            end = engine.config.quietHours.end
            usageData = UsageData.enabled
            notifier.refreshAuthorization()
        }
        // Re-show an open preview with the new choice, in the case it was showing.
        .onChange(of: engine.config.alertStyles) { _, styles in
            if PopupPanel.isPreviewShowing { PopupPanel.showPreview(PopupPanel.lastPreview, styles: styles) }
        }
        .onChange(of: engine.config.quietHours.start) { _, value in start = value }
        .onChange(of: engine.config.quietHours.end) { _, value in end = value }
        .onChange(of: edits.commandSystemChanges) { _, _ in usageData = UsageData.enabled }
    }

    private func showLog() {
        logProblem = ""
        exportingLog = true
        Task {
            defer { exportingLog = false }
            do {
                let file = try await Task.detached { try LogExport.export() }.value
                if let file {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                } else {
                    logProblem = localized("No log entries could be read.")
                }
            } catch {
                logProblem = localized("Couldn't save the log.")
            }
        }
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
            case .authorized, .provisional: PDPill(localized("Allowed"), symbol: "checkmark", role: .ready)
            case .denied: PDPill(localized("Off"), symbol: "exclamationmark.triangle.fill", role: .turn)
            default: Text("Not decided yet").foregroundStyle(Theme.look.secondaryInk)
            }
        }
    }
}

struct CommandLineSettingsGroup: View {
    let engine: Engine
    let edits: SettingsEdits
    @State private var installed = false
    private var rendering: Bool { CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--render-") } }
    private var executable: String {
        let installed = "/Applications/NtfyBar.app/Contents/MacOS/NtfyBar"
        return rendering ? installed : Bundle.main.executablePath ?? installed
    }

    private func findCommand() -> Bool {
        guard !rendering, let target = CommandLineClient.realPath(executable) else { return false }
        return ["/usr/local/bin", "/opt/homebrew/bin", NSHomeDirectory() + "/.local/bin"].contains { directory in
            let path = directory + "/ntfybar"
            return (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
                && CommandLineClient.realPath(path) == target
        }
    }

    static func installLine(executable: String, writableDirectory: (String) -> Bool) -> String {
        let quoted = executable.reduce(into: "") { result, character in
            if ["\\", "\"", "$", "`"].contains(character) { result.append("\\") }
            result.append(character)
        }
        if let directory = ["/opt/homebrew/bin", "/usr/local/bin"].first(where: writableDirectory) {
            return "ln -sf \"\(quoted)\" \(directory)/ntfybar"
        }
        return "sudo mkdir -p /usr/local/bin && sudo ln -sf \"\(quoted)\" /usr/local/bin/ntfybar"
    }

    private var installLine: String {
        Self.installLine(executable: executable) { path in
            var directory = ObjCBool(false)
            let manager = FileManager.default
            return !rendering && manager.fileExists(atPath: path, isDirectory: &directory)
                && directory.boolValue && manager.isWritableFile(atPath: path)
        }
    }

    var body: some View {
        PDGroup(localized("Command line")) {
            PDToggle(localized("Let commands change protected settings"),
                     caption: localized("Allows commands to silence alerts, shorten history, and change automation you set up."),
                     isOn: configBinding(engine, \.commands.allowProtected))
            PDBlock {
                VStack(alignment: .leading, spacing: PDSpace.gap) {
                    PDCaption(installed ? localized("ntfybar is linked to this app.") : localized("Terminal doesn't know ntfybar yet. Copy this line and run it there."))
                    if !installed {
                        HStack {
                            Text(verbatim: installLine).font(PDType.code).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                            Spacer(minLength: 4)
                            Button(localized("Copy")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(installLine, forType: .string)
                            }.pdButton(small: true, tip: localized("Copy this line for Terminal"))
                        }
                    }
                }
            }
        }
        .onOpen(edits) { installed = findCommand() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            installed = findCommand()
        }
    }
}

struct ServersTab: View {
    let engine: Engine
    @Bindable var edits: SettingsEdits
    @State private var confirmRemove = false

    var body: some View {
        let inUse = engine.config.topics.contains { $0.serverId == edits.serverId }
        HStack(spacing: 0) {
            SidebarPane(selection: $edits.serverId, onAdd: addServer, onRemove: { confirmRemove = true }, removeDisabled: edits.serverId == nil || inUse,
                        removeHelp: inUse ? localized("Remove. A server still used by a topic can't be removed") : localized("Remove")) {
                ForEach(engine.config.servers) { s in
                    SidebarRow(icon: "server.rack", title: s.baseURL?.host() ?? localized("Invalid URL"), subtitle: s.needsSignIn ? localized("Sign in again") : authKind(s.auth))
                        .pdItem(selected: edits.serverId == s.id, rowHeight: SidebarRow.height).tag(s.id)
                }
            } extraButtons: { EmptyView() }
            if let new = edits.newServer {
                ServerEditor(engine: engine, edit: new, onCancel: { edits.cancel(\.newServer, \.serverId, in: engine.config.servers.map(\.id)) }) { saved in
                    edits.newServer = nil
                    edits.serverId = saved
                }
                .id("new")
            } else if let id = edits.serverId, let server = engine.config.server(id) {
                ServerEditor(engine: engine, edit: edits.server(id) { ServerEdit(server) }, onRemove: { confirmRemove = true }) { _ in }.id(id)
            } else {
                EmptyPane(icon: "server.rack", title: localized("Select a server"), text: localized("Add your own ntfy server with +. ntfy.sh is built in."))
            }
        }
        .onOpen(edits) { if edits.serverId == nil, edits.newServer == nil { edits.serverId = engine.config.servers.first?.id } }
        .alert("Remove this server?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its address and sign-in details are deleted from NtfyBar.")
        }
    }

    private func addServer() {
        edits.add(\.newServer, \.serverId) { ServerEdit(ServerConfig(url: "https://")) }
    }

    private func authKind(_ auth: ServerAuth) -> String {
        switch auth {
        case .none: localized("No sign-in")
        case .basic: localized("Username and password")
        case .token: localized("Access token")
        }
    }

    private func remove() {
        guard let id = edits.serverId else { return }
        try? engine.update { $0.servers.removeAll { $0.id == id } }
        edits.serverId = engine.config.servers.first?.id
    }
}

/// A server being edited: nothing is stored before Save.
@MainActor @Observable
final class ServerEdit: SettingsEdits.KeptEdit {
    private(set) var base: ServerConfig
    var draft: ServerConfig { didSet { if draft != oldValue { clearConnectionResult() } } }
    var authType: String { didSet { if authType != oldValue { clearConnectionResult() } } }
    var error: String?
    private(set) var isTesting = false
    private(set) var connectionResult: ConnectionResult?
    private var revision = 0

    private struct Fields: Equatable {
        var user = ""
        var pass = ""
        var token = ""

        init(_ auth: ServerAuth) {
            switch auth {
            case .none: break
            case let .basic(u, p): (user, pass) = (u, p)
            case let .token(t): token = t
            }
        }

        func auth(for type: String) -> ServerAuth {
            switch type {
            case "basic": .basic(user: user, pass: pass)
            case "token": .token(token)
            default: .none
            }
        }
    }

    private var entered: [String?: Fields] = [:] { didSet { if entered != oldValue { clearConnectionResult() } } }
    private var restored = false

    private var savedFields: Fields {
        Fields(base.loginFor != nil && draft.origin == base.loginFor ? base.auth : .none)
    }

    private var fields: Fields {
        get { entered[draft.origin] ?? savedFields }
        set { entered[draft.origin] = newValue }
    }

    var user: String { get { fields.user } set { fields.user = newValue } }
    var pass: String { get { fields.pass } set { fields.pass = newValue } }
    var token: String { get { fields.token } set { fields.token = newValue } }
    var auth: ServerAuth { fields.auth(for: authType) }
    var needsSignIn: Bool {
        (base.auth != .none && (base.loginFor == nil || draft.origin != base.loginFor))
            || (restored && auth != base.auth && ((authType == "basic" && pass.isEmpty) || (authType == "token" && token.isEmpty)))
    }
    /// The sign-in was not touched and still belongs to the address in the field.
    var keepsLogin: Bool { base.auth != .none && auth == base.auth && draft.origin == base.loginFor }
    var isClean: Bool { draft == base && auth == savedFields.auth(for: Self.kind(base.auth)) }

    init(_ server: ServerConfig) {
        (base, draft, authType) = (server, server, Self.kind(server.auth))
    }

    convenience init(_ saved: Drafts.ServerEdit, base: ServerConfig) {
        self.init(base)
        restored = true
        if let url = saved.url { draft.url = url }
        if let authType = saved.authType { self.authType = authType }
        if let user = saved.user, user != self.user {
            self.user = user
            pass = ""
        }
    }

    func stored(isNew: Bool) -> Drafts.ServerEdit {
        let address = isNew || draft.url != base.url ? Self.addressForDraft(draft.url) : nil
        let username = authType == "basic" && (isNew || user != savedFields.user) ? user : nil
        let type = isNew || draft.origin != base.origin || authType != Self.kind(base.auth) || username != nil ? authType : nil
        return .init(id: base.id, url: address, authType: type, user: username)
    }

    private static func addressForDraft(_ url: String) -> String? {
        guard url.contains("@") || url.contains("?") || url.contains("#") else { return url }
        guard var parts = URLComponents(string: url), parts.host != nil else { return nil }
        (parts.user, parts.password, parts.query, parts.fragment) = (nil, nil, nil, nil)
        return parts.string
    }

    private static func kind(_ auth: ServerAuth) -> String {
        switch auth {
        case .none: "none"
        case .basic: "basic"
        case .token: "token"
        }
    }

    func follow(_ server: ServerConfig) {
        (base, draft, authType) = (server, server, Self.kind(server.auth))
        entered.removeAll()
        restored = false
        clearConnectionResult()
    }

    func clearConnectionResult() {
        revision += 1
        connectionResult = nil
        error = nil
    }

    func testConnection(using check: (ServerConfig) async -> ConnectionResult) async {
        guard !isTesting else { return }
        clearConnectionResult()
        guard let server = validatedServer(invalidURL: ConnectionResult.invalidURL.message) else { return }
        let started = revision
        isTesting = true
        let result = await check(server)
        isTesting = false
        if started == revision { connectionResult = result }
    }

    func validatedServer(invalidURL: String) -> ServerConfig? {
        guard let url = draft.baseURL else {
            error = invalidURL
            return nil
        }
        let asksSignIn = needsSignIn || draft.origin != base.origin
        if asksSignIn, authType == "basic", pass.isEmpty {
            error = localized("Enter the password for this address.")
            return nil
        }
        if asksSignIn, authType == "token", token.isEmpty {
            error = localized("Enter the access token for this address.")
            return nil
        }
        var server = draft
        server.url = url.absoluteString
        server.auth = auth
        return server
    }
}

struct ServerEditor: View {
    let engine: Engine
    @Bindable var edit: ServerEdit
    var onRemove: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil
    let onDone: (UUID?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            PDPane {
                PDGroup(localized("Server"), caption: localized("Credentials are stored in NtfyBar's config file (readable only by you). Redirects are never followed — enter the server's final URL.")) {
                    PDField(localized("URL"), text: $edit.draft.url, prompt: "https://ntfy.sh")
                    PDPicker(localized("Sign-in"), selection: $edit.authType) {
                        Text("None").tag("none")
                        Text("Username and password").tag("basic")
                        Text("Access token").tag("token")
                    }
                    if edit.authType == "basic" {
                        PDField(localized("Username"), text: $edit.user)
                        PDField(localized("Password"), text: $edit.pass, secret: true)
                    } else if edit.authType == "token" {
                        PDField(localized("Token"), text: $edit.token, prompt: "tk_…", secret: true)
                    }
                    if edit.needsSignIn, edit.authType != "none" {
                        PDBlock {
                            Text("Enter the sign-in for this address. A saved login is only used for the server it was saved for.")
                        }
                    }
                    if edit.authType != "none", edit.draft.url.lowercased().hasPrefix("http://") {
                        PDBlock {
                            Label("Plain http sends these credentials unencrypted.", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(Theme.look.tone(.turn).ink)
                        }
                    }
                }
            }
            saveBar
        }
        .onExitCommand(perform: onCancel)  // Escape while typing in a field never reaches the button
        .onDisappear { edit.clearConnectionResult() }
    }

    var saveBar: some View {
        VStack(spacing: 0) {
            if edit.error != nil || edit.isTesting || edit.connectionResult != nil {
                Group {
                    if let error = edit.error {
                        PDProblem(error)
                    } else if edit.isTesting {
                        Text("Asking the server…").font(PDType.font(13)).foregroundStyle(Theme.look.secondaryInk)
                    } else if let result = edit.connectionResult {
                        if result == .ok { PDDone(result.message) } else { PDProblem(result.message) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 8)
            }
            PDSaveBar {
                if onRemove != nil {
                    let inUse = engine.config.topics.contains { $0.serverId == edit.draft.id }
                    Button(localized("Remove Server…"), role: .destructive) { onRemove?() }
                        .pdButton(tip: inUse ? localized("Remove or move its topics first") : localized("Delete this server from NtfyBar"))
                        .disabled(inUse)
                }
                Button(localized("Test Connection"), action: testConnection)
                    .pdButton(tip: localized("Asks the server with this sign-in, without saving"))
                    .disabled(edit.isTesting)
                if let onCancel { CancelNew(tip: localized("Don't add this server (Esc)"), action: onCancel) } else { DiscardEdit(edit: edit) { edit.error = nil } }
                Button(localized("Save"), action: save).keyboardShortcut(.defaultAction).pdButton(.filled, tip: localized("Save this server (↩)"))
            }
        }
    }

    private func testConnection() {
        Task {
            await edit.testConnection { server in
                let topics = engine.config.topics.filter { $0.enabled && $0.serverId == server.id }.map(\.topic)
                return await engine.testConnection(server, topics: topics)
            }
        }
    }

    private func save() {
        edit.clearConnectionResult()
        guard var server = edit.validatedServer(invalidURL: localized("Enter an http(s) URL without user name, query or #fragment.")) else { return }
        let changed = !edit.isClean
        do {
            try engine.update { c in
                if let i = c.servers.firstIndex(where: { $0.id == server.id }) {
                    let present = c.servers[i]
                    if edit.keepsLogin, present.loginFor == server.origin { server.auth = present.auth }  // a newer one for the same address
                    if changed { c.servers[i] = server } else { server = present }
                } else { c.servers.append(server) }
            }
        } catch {
            edit.error = localized("Couldn't save the server.")
            return
        }
        edit.follow(server)
        onDone(server.id)
    }
}

struct AboutTab: View {
    private let info = Bundle.main.infoDictionary ?? [:]

    var body: some View {
        PDPane {
            PDGroup {
                VStack(spacing: 10) {
                    Image(nsImage: PDApp.icon ?? NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                    Text("NtfyBar").font(PDType.sentence)
                    Text("Version \(info["CFBundleShortVersionString"] as? String ?? "dev") (\(info["CFBundleVersion"] as? String ?? "dev"))")
                        .foregroundStyle(Theme.look.secondaryInk)
                    Button("Check for Updates…") { Updates.check() }.pdButton(tip: localized("Look for a newer version"))
                    HStack {
                        Button("About NtfyBar…") { AboutWindow.show() }.pdButton(tip: localized("Who made it, and links"))
                        Button("Welcome Guide…") { WelcomeWindow.show() }.pdButton(tip: localized("The first-launch window again"))
                        Button("NtfyBar Guide") { GuideWindow.showTour() }
                            .pdButton(tip: localized("A short tour of topics, popups, shortcuts, rules and History"))
                        Button("Support on Ko-fi ☕") { NSWorkspace.shared.open(NtfyBarApp.koFiURL) }.pdButton(.filled, tip: localized("Open Ko-fi in the browser"))
                    }
                    .padding(.top, 4)
                }
                .padding(.vertical, 24).frame(maxWidth: .infinity)
            }
        }
    }
}

/// Settings › General › Popup style: one style per priority case, each with Preview, and Restore Defaults.
/// Takes a binding, not the engine, so tests and Guide pictures never touch the real config.
struct PopupStyleSection: View {
    @Binding var styles: [PopupUrgency: AlertStyle]
    var groupRows: Binding<GroupRows> = .constant(.clickToExpand)
    var preview: (PopupUrgency) -> Void = { _ in }

    var body: some View {
        PDGroup(localized("Popup style"), caption: localized("Thread gathers messages in one panel of chat bubbles, grouped by topic. Hairline is a flat card. Capsule is a one-line pill and Island a small tab under the menu bar; both stay small until you point at or click them. Several popups at once share one panel, a row each: click a row to open it, or set Messages in a group to Always expanded. Popups without a priority, like a plugin's, follow their colour: warning counts as High, critical as Urgent.")) {
            ForEach(PopupUrgency.allCases, id: \.self) { u in
                PDLine(Self.label(u)) {
                    HStack(spacing: 8) {
                        Picker(Self.label(u), selection: Binding(get: { styles[u] ?? u.defaultStyle }, set: { styles[u] = $0 })) {
                            ForEach(AlertStyle.allCases, id: \.self) { Text(Self.name($0)).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        Button("Preview") { preview(u) }
                            .pdButton(small: true, tip: Self.previewTip(u))
                    }
                }
            }
            PDPicker(localized("Messages in a group"), selection: groupRows) {
                Text("Click to expand").tag(GroupRows.clickToExpand)
                Text("Always expanded").tag(GroupRows.alwaysExpanded)
            }
            .help("When several popups arrive together they share one panel, one row each")
            PDBlock {
                HStack {
                    Spacer()
                    Button("Restore Defaults") {
                        styles = [:]
                        groupRows.wrappedValue = .clickToExpand
                    }
                    .pdButton(small: true, tip: localized("The first styles again, and Click to expand"))
                    .disabled(groupRows.wrappedValue == .clickToExpand
                              && PopupUrgency.allCases.allSatisfy { (styles[$0] ?? $0.defaultStyle) == $0.defaultStyle })
                }
            }
        }
    }

    static func label(_ u: PopupUrgency) -> String {
        switch u {
        case .low: localized("Low and min priority")
        case .normal: localized("Default priority")
        case .high: localized("High priority")
        case .urgent: localized("Urgent priority")
        }
    }

    private static func previewTip(_ u: PopupUrgency) -> String {
        switch u {
        case .low: localized("Show a sample low and min priority popup")
        case .normal: localized("Show a sample default priority popup")
        case .high: localized("Show a sample high priority popup")
        case .urgent: localized("Show a sample urgent priority popup")
        }
    }

    static func name(_ style: AlertStyle) -> String {
        switch style {
        case .hairline: localized("Hairline")
        case .capsule: localized("Capsule")
        case .island: localized("Island")
        case .thread: localized("Thread")
        }
    }
}


/// Which topics the bell's panel lists. A popover, not a menu: it stays open while several are picked.
private struct PanelTopicsRow: View {
    let engine: Engine
    @State private var choosing = false

    var body: some View {
        let topics = engine.config.topics, shown = topics.count { $0.inPanel }
        PDLine(localized("Topics in the panel")) {
            Button(shown == topics.count ? "All Topics…" : "\(shown) of \(topics.count)…") { choosing = true }
                .pdButton(small: true, tip: localized("Choose the topics the bell's panel lists"))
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
                        Toggle(t.localizedLabel, isOn: Binding(get: { t.inPanel }, set: { on in set { if $0.id == t.id { $0.inPanel = on } } })).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: min(CGFloat(topics.count) * 25, 320))
            Divider()
            HStack {
                Button("Select All") { set { $0.inPanel = true } }.pdButton(small: true, tip: localized("List every topic")).disabled(topics.allSatisfy(\.inPanel))
                Button("Select None") { set { $0.inPanel = false } }.pdButton(small: true, tip: localized("List no topic")).disabled(!topics.contains(where: \.inPanel))
            }
        }
        .toggleStyle(.checkbox).font(PDType.font(13)).foregroundStyle(Theme.look.ink)
        .padding(14).frame(width: 260)
    }

    private func set(_ change: (inout TopicConfig) -> Void) {
        try? engine.update { c in for i in c.topics.indices { change(&c.topics[i]) } }
    }
}

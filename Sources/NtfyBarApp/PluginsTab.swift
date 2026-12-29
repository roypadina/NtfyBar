import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

/// What the consent sheet shows, for a package already on disk (bundled / local) or one that was
/// downloaded and verified but not yet written (marketplace install).
struct ConsentRequest: Identifiable {
    enum Kind { case package(PluginManager.Package), install(PreparedInstall) }

    let kind: Kind
    var manifest: PluginManifest {
        switch kind {
        case let .package(p): p.manifest!
        case let .install(i): i.manifest
        }
    }
    var id: String { manifest.id }
    var verified: Bool {
        switch kind {
        case let .package(p): p.verified
        case let .install(i): i.marketplaceURL == PluginSettings.officialMarketplace
        }
    }
}

/// What the Plugins page shows: a marketplace's list and a running download outlive a look at another page.
@MainActor @Observable
final class PluginsEdit {
    var section = "installed"
    var consent: ConsentRequest?
    var available: [(source: String, entry: MarketplaceEntry)] = []
    var busy = false
    var status: String?
    var newMarketplace = ""
}

struct PluginsTab: View {
    let model: AppModel
    let engine: Engine
    @Bindable var edit: PluginsEdit
    @State private var uninstalling: PluginManager.Package?

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $edit.section) {
                Text("Installed").tag("installed")
                Text("Available").tag("available")
                Text("Sources").tag("sources")
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 10)
            if edit.section == "installed" {
                PDCaption(localized("Cards appear in a topic's Popup › Style; conditions and actions appear in a rule's pickers — after you enable the plugin."))
                    .padding(.horizontal, 24).padding(.bottom, 8)
            }
            switch edit.section {
            case "available": availableView
            case "sources": sourcesView
            default: installedView
            }
        }
        .sheet(item: $edit.consent) { req in
            ConsentSheet(request: req, onAllow: { allow(req) }, onCancel: { edit.consent = nil })
        }
        .confirmationDialog(uninstalling.map { localized("Uninstall \($0.manifest.map { localizedPlugin($0.name) } ?? $0.id)?") } ?? localized("Uninstall?"),
                            isPresented: Binding(get: { uninstalling != nil }, set: { if !$0 { uninstalling = nil } }),
                            titleVisibility: .visible, presenting: uninstalling) { pkg in
            Button("Uninstall", role: .destructive) { try? engine.uninstallPlugin(pkg.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its saved data and permissions are removed. You can install it again from Available.")
        }
    }

    // MARK: installed

    @ViewBuilder private var installedView: some View {
        if engine.pluginPackages.isEmpty {
            EmptyPane(icon: "puzzlepiece.extension", title: localized("No plugins yet"), text: localized("Browse Available, or add a folder under Sources."))
        } else {
            installedList
        }
    }

    private var installedList: some View {
        PDPane {
            ForEach(engine.pluginPackages) { pkg in
                PDGroup {
                    PDBlock { packageHeader(pkg) }
                    switch pkg.state {
                    case .needsConsent:
                        PDLine(pkg.manifest.map { engine.config.plugins.grants[$0.id] == nil ? localized("Not enabled yet.") : localized("Asks for new permissions.") } ?? "") {
                            Button("Review and Enable…") { edit.consent = ConsentRequest(kind: .package(pkg)) }
                                .pdButton(small: true, tip: localized("See what it asks for, then allow it"))
                        }
                    case .disabled:
                        PDToggle(localized("Enabled"), isOn: Binding(get: { false }, set: { _ in try? engine.setPluginEnabled(pkg.id, true) }))
                    case .active:
                        PDToggle(localized("Enabled"), isOn: Binding(get: { true }, set: { _ in try? engine.setPluginEnabled(pkg.id, false) }))
                        if let m = pkg.manifest {
                            ForEach(m.grantedPermissions, id: \.self) { p in
                                PDToggle(p.consent, caption: m.permissionReasons?[p.rawValue].map { localized("Plugin says: \(localizedPlugin($0))") } ?? "",
                                         isOn: Binding(get: { engine.isGranted(pkg.id, p) },
                                                       set: { try? engine.setPermission(p, pluginId: pkg.id, granted: $0) }))
                            }
                        }
                    case .invalid:
                        EmptyView()
                    }
                    ForEach(pkg.errors, id: \.self) { e in
                        PDBlock {
                            Label(e, systemImage: "exclamationmark.triangle").font(PDType.small).foregroundStyle(Theme.look.tone(pkg.state == .invalid ? .fix : .turn).ink)
                        }
                    }
                }
            }
        }
    }

    /// Name, version, source pill, unverified pill, Uninstall.
    private func packageHeader(_ pkg: PluginManager.Package) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(pkg.manifest.map { localizedPlugin($0.name) } ?? pkg.id).fontWeight(.semibold)
                if let m = pkg.manifest { Text(m.version).foregroundStyle(Theme.look.secondaryInk) }
                PDPill(sourceName(pkg.source), symbol: "shippingbox", role: .news)
                if !pkg.verified { PDPill(localized("Unverified"), symbol: "exclamationmark.shield", role: .turn) }
                Spacer()
                if pkg.source == .installed {
                    Button(role: .destructive) { uninstalling = pkg } label: {
                        Label("Uninstall", systemImage: "trash")
                    }
                    .pdButton(small: true, tip: localized("Remove this plugin"))
                }
            }
            if let m = pkg.manifest {
                Text(localizedPlugin(m.description)).font(PDType.small).foregroundStyle(Theme.look.secondaryInk)
                if !m.providers.isEmpty {
                    let capabilities = m.providers.map { p in
                        let name = localizedPlugin(p.name)
                        if p.kind == "condition" { return localized("\(name) — rule condition") }
                        if m.popup != nil { return localized("\(name) — popup card for a topic or a rule") }
                        return localized("\(name) — rule action")
                    }.joined(separator: " · ")
                    Text(localized("Adds: \(capabilities)"))
                        .font(PDType.small).foregroundStyle(Theme.look.secondaryInk).lineLimit(3)
                }
                if let author = m.author?.name { Text("by \(author)").font(PDType.small).foregroundStyle(Theme.look.secondaryInk) }
            }
        }
    }

    private func sourceName(_ s: PluginManager.Source) -> String {
        switch s {
        case .bundled: localized("Bundled")
        case .installed: localized("Marketplace")
        case .local: localized("Local folder")
        }
    }

    // MARK: available

    private var availableView: some View {
        PDPane {
            PDGroup(caption: localized("NtfyBar only contacts marketplaces when you press Refresh or Install. Every file is checked against its published SHA-256 before anything is written.")) {
                PDBlock {
                    HStack(spacing: PDSpace.gap) {
                        Button(edit.busy ? "Loading…" : "Refresh") { refresh() }.pdButton(small: true, tip: localized("Ask the marketplaces for their plugins")).disabled(edit.busy)
                        if edit.busy { ProgressView().controlSize(.small) }
                        if let status = edit.status { Text(status).foregroundStyle(Theme.look.secondaryInk).lineLimit(2) }
                    }
                }
            }
            ForEach(edit.available, id: \.entry.id) { item in
                PDGroup { PDBlock {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .top, spacing: 6) {
                            Text(localizedPlugin(item.entry.name)).fontWeight(.semibold)
                            Text(item.entry.version).foregroundStyle(Theme.look.secondaryInk)
                            if item.source != PluginSettings.officialMarketplace {
                                PDPill(localized("Unverified"), symbol: "exclamationmark.shield", role: .turn)
                            }
                            Spacer()
                            let installed = engine.pluginPackages.first { $0.id == item.entry.id && $0.source == .installed }?.manifest
                            if let conflict = engine.installConflict(id: item.entry.id, marketplaceURL: item.source) {
                                Text(conflict).font(PDType.small).foregroundStyle(Theme.look.secondaryInk).multilineTextAlignment(.trailing).frame(maxWidth: 200)
                            } else if let label = Self.installLabel(available: item.entry.version, installed: installed?.version) {
                                Button(label) { install(item.entry, from: item.source) }
                                    .pdButton(small: true, tip: localized("Download it and see what it asks for")).disabled(edit.busy)
                            } else {
                                PDPill(localized("Installed"), symbol: "checkmark", role: .done)
                            }
                        }
                        Text(localizedPlugin(item.entry.description)).font(PDType.small).foregroundStyle(Theme.look.secondaryInk).lineLimit(2)
                        Text(item.entry.permissions.isEmpty ? localized("No extra permissions")
                             : localized("Asks for: \(item.entry.permissions.map { Permission(rawValue: $0)?.label ?? $0 }.joined(separator: localized(", ")))"))
                            .font(PDType.small).foregroundStyle(Theme.look.secondaryInk)
                        Text(item.source == PluginSettings.officialMarketplace ? localized("From the official marketplace")
                             : localized("From \(URL(string: item.source)?.host() ?? item.source)"))
                            .font(PDType.small).foregroundStyle(Theme.look.secondaryInk)
                    }
                } }
            }
        }
    }

    static func installLabel(available: String, installed: String?) -> String? {
        guard let installed else { return localized("Install…") }
        return PluginManifest.compareVersions(available, installed) == .orderedDescending ? localized("Update…") : nil
    }

    private func refresh() {
        edit.busy = true
        edit.status = nil
        let urls = engine.config.plugins.marketplaces
        Task { @MainActor in
            var found: [(String, MarketplaceEntry)] = []
            var failures: [(source: String, reason: String)] = []
            for text in urls {
                guard let url = URL(string: text) else { failures.append((text, localized("not a valid URL"))); continue }
                do {
                    let index = try await Marketplace.fetchIndex(url, session: EffectPerformer.actionSession)
                    found += index.plugins.map { (text, $0) }
                } catch {
                    let reason = (error as? MarketplaceError).map { String(describing: $0) } ?? error.localizedDescription
                    failures.append((url.host() ?? text, reason))
                }
            }
            edit.available = found
            if let first = failures.first {
                switch failures.count {
                case 1: edit.status = localized("Couldn't load \(first.source): \(first.reason)")
                case 2: edit.status = localized("Couldn't load \(first.source): \(first.reason) (1 more failed)")
                default: edit.status = localized("Couldn't load \(first.source): \(first.reason) (\(failures.count - 1) more failed)")
                }
            } else {
                edit.status = found.count == 1 ? localized("1 plugin available.") : localized("\(found.count) plugins available.")
            }
            edit.busy = false
        }
    }

    private func install(_ entry: MarketplaceEntry, from source: String) {
        edit.busy = true
        edit.status = localized("Downloading and verifying \(localizedPlugin(entry.name))…")
        let version = engine.plugins.appVersion
        Task { @MainActor in
            do {
                let prepared = try await Marketplace.prepare(entry, marketplaceURL: source, session: EffectPerformer.actionSession,
                                                             appVersion: version)
                edit.status = nil
                edit.consent = ConsentRequest(kind: .install(prepared))
            } catch {
                edit.status = String(describing: error)
            }
            edit.busy = false
        }
    }

    private func allow(_ req: ConsentRequest) {
        edit.consent = nil
        do {
            switch req.kind {
            case let .package(pkg): try engine.consent(to: pkg)
            case let .install(prepared): try engine.install(prepared)
            }
            edit.status = nil
            edit.section = "installed"
        } catch {
            edit.status = error.localizedDescription
        }
    }

    // MARK: sources

    private var sourcesView: some View {
        PDPane {
            PDGroup(localized("Local folders"), caption: localized("For developing your own plugins: a folder with plugin.json, or a folder of such folders. Local plugins are marked as unverified.")) {
                ForEach(engine.config.plugins.localFolders, id: \.self) { path in
                    PDBlock {
                        HStack {
                            Image(systemName: "folder").foregroundStyle(Theme.look.secondaryInk)
                            Text((path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            removeButton { try? engine.removePluginFolder(path) }
                        }
                    }
                }
                PDBlock {
                    HStack(spacing: PDSpace.gap) {
                        Button("Add Folder…", action: addFolder).pdButton(small: true, tip: localized("Choose a folder with a plugin in it"))
                        Button("Reload Plugins") { engine.reloadPlugins() }.pdButton(small: true, tip: localized("Read the plugins' files again"))
                    }
                }
            }
            PDGroup(localized("Marketplaces")) {
                ForEach(engine.config.plugins.marketplaces, id: \.self) { url in
                    PDBlock {
                        HStack {
                            Image(systemName: "globe").foregroundStyle(Theme.look.secondaryInk)
                            Text(url == PluginSettings.officialMarketplace ? localized("Official (NtfyBar-Plugins)") : url).lineLimit(1).truncationMode(.middle)
                            if url == PluginSettings.officialMarketplace { PDPill(localized("Official"), symbol: "checkmark.seal", role: .news) }
                            Spacer()
                            removeButton { try? engine.update { $0.plugins.marketplaces.removeAll { $0 == url } } }
                        }
                    }
                }
                PDBlock {
                    HStack(spacing: PDSpace.gap) {
                        TextField("Marketplace address", text: $edit.newMarketplace, prompt: example("https://…/marketplace.json")).labelsHidden().pdField()
                        Button("Add") {
                            guard let url = URL(string: edit.newMarketplace), url.scheme == "https", url.host() != nil else { return }
                            try? engine.update { c in if !c.plugins.marketplaces.contains(url.absoluteString) { c.plugins.marketplaces.append(url.absoluteString) } }
                            edit.newMarketplace = ""
                        }
                        .pdButton(small: true, tip: localized("Add this marketplace"))
                    }
                }
            }
        }
    }

    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button(role: .destructive, action: action) { Image(systemName: "trash") }
            .buttonStyle(.borderless).foregroundStyle(Theme.look.secondaryInk).help("Remove").accessibilityLabel("Remove")
    }

    private func updateFolders(_ change: (inout [String]) -> Void) {
        try? engine.update { change(&$0.plugins.localFolders) }
        engine.reloadPlugins()
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = localized("Add")
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        updateFolders { if !$0.contains(url.path) { $0.append(url.path) } }
    }
}

struct ConsentSheet: View {
    let request: ConsentRequest
    let onAllow: () -> Void
    let onCancel: () -> Void

    var body: some View {
        let m = request.manifest
        PDSheet(localized("Enable “\(localizedPlugin(m.name))” \(m.version)?"), text: m.author.map { localized("by \($0.name)") } ?? "",
                icon: PDIcon(request.verified ? "puzzlepiece.extension.fill" : "exclamationmark.shield.fill"), role: request.verified ? .news : .turn) {
            VStack(alignment: .leading, spacing: 14) {
                if !request.verified {
                    PDBanner(localized("Unverified source. Only continue if you trust whoever made this plugin."), symbol: "exclamationmark.shield", role: .turn, lines: nil) {}
                }
                Text("It will be able to:").font(PDType.title)
                VStack(alignment: .leading, spacing: 10) {
                    Label(Permission.implicitConsent, systemImage: "envelope.open")
                    ForEach(m.grantedPermissions, id: \.self) { p in
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.consent)
                                if let reason = m.permissionReasons?[p.rawValue] {
                                    Text("Why: \(localizedPlugin(reason))").font(PDType.meta).foregroundStyle(Theme.look.secondaryInk)
                                }
                            }
                        } icon: {
                            Image(systemName: icon(p))
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Text("Plugins can never run commands, use the network, read your clipboard or files, change your settings, or subscribe to topics.")
                    .font(PDType.meta).foregroundStyle(Theme.look.secondaryInk).fixedSize(horizontal: false, vertical: true)
            }
        } buttons: {
            Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction).pdButton(tip: localized("Leave the plugin off (Esc)"))
            Button("Allow and Enable", action: onAllow).keyboardShortcut(.defaultAction).pdButton(.filled, tip: localized("Allow all this and turn the plugin on (↩)"))
        }
        .frame(width: 460)
        .windowLook()
    }

    private func icon(_ p: Permission) -> String {
        switch p {
        case .historyRead: "clock.arrow.circlepath"
        case .topicsRead: "list.bullet"
        case .publish: "paperplane"
        case .clipboardWrite: "doc.on.clipboard"
        case .openURL: "safari"
        case .storage: "externaldrive"
        case .ui: "rectangle.on.rectangle"
        }
    }
}

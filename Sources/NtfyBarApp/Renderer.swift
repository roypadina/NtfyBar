import AppKit
import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

/// `--render-settings|--render-popup|--render-panel|--render-history|--render-publish <png>`: draws a view with demo data, off
/// screen, for the README and wiki. Uses a throwaway config dir, never the real one, and never
/// connects anywhere. PNGs keep only IHDR/IDAT/IEND (no colour-profile name, no metadata).
@MainActor
enum Renderer {
    static func run(_ flag: String, to url: URL) -> Bool {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ntfybar-render-\(UUID().uuidString)")
        let environment = ProcessInfo.processInfo.environment
        let panelMode = environment["NTFYBAR_RENDER_PANEL"] ?? ""
        let historyOpen = flag == "--render-history" && environment["NTFYBAR_RENDER_HISTORY"] == "open"
        let historyExamples = historyOpen || (flag == "--render-panel" && ["steps", "notice", "snoozed"].contains(panelMode))
        let retentionExample = flag == "--render-settings" && environment["NTFYBAR_RENDER_RETENTION"] == "1"
        setenv("NTFYBAR_CONFIG_DIR", dir.path, 1)  // a view that reads AppModel.shared must never reach the real settings
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = NSApplication.shared
        let oldAppearance = NSApp.appearance
        defer { NSApp.appearance = oldAppearance }
        NSApp.appearance = NSAppearance(named: ProcessInfo.processInfo.environment["NTFYBAR_RENDER_DARK"] == "1" ? .darkAqua : .aqua)
        let store = ConfigStore(directory: dir)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Offline.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let model: AppModel
        do {
            try DemoData.write(to: store, historyExamples: historyExamples, retentionExample: retentionExample)
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0"
            model = AppModel(engine: try Engine(store: store, session: session,
                                               bundledPlugins: Bundle.main.resourceURL?.appendingPathComponent("BundledPlugins"), appVersion: version))
        } catch {
            FileHandle.standardError.write(Data("NtfyBar: demo data: \(error)\n".utf8))
            return false
        }
        if let assets = ProcessInfo.processInfo.environment["NTFYBAR_ASSETS"] { PDApp.icon = NSImage(contentsOfFile: assets + "/AppIcon.icns") }  // no bundle, no icon
        defer {
            model.engine.stop()
            if historyExamples, panelMode == "snoozed" { PopupPanel.snoozes.cancel(message: "\(DemoData.builds.uuidString)/demo1") }
        }
        if let picture = model.engine.history.message(topicId: DemoData.home, id: DemoData.pictureID) {
            model.performer.recordSavedFile(dir.appendingPathComponent("photo.png"), for: picture)
        }
        if historyExamples {
            let deadline = Date().addingTimeInterval(1)
            while model.notices.entries.count < 2, Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            guard model.notices.entries.count == 2 else { return false }
        }
        let view: AnyView
        switch flag {
        case "--render-popup":
            view = AnyView(PopupView(state: PopupState(PopupContent.forMessage(DemoData.popupRequest(model.engine))),
                                     forceOpen: true)
                .padding(24))
        case "--render-panel":  // NTFYBAR_RENDER_PANEL: open, filter, empty, offline, paused, muted, undo, topics (the Settings list)
            let state = panelMode
            let list = RecentList(model: model, defaults: UserDefaults(suiteName: "ntfybar-render-\(UUID().uuidString)")!)  // never written
            switch state {
            case "steps", "notice", "snoozed":
                if state == "steps", let message = list.messages.first { list.toggle(message) }
                if state == "notice" {
                    if let notice = model.notices.entries.first(where: { $0.kind == "files" }) { list.toggle(.notice(notice)) }
                }
                if state == "snoozed", let message = list.messages.first(where: { !$0.read }) {
                    PopupPanel.snoozes.snooze(message.id, seconds: 900, ifEligible: { false }) {}
                }
            case "open": list.toggle(list.messages[0])
            case "picture":
                if let picture = list.messages.first(where: { $0.ntfy.id == DemoData.pictureID }) { list.toggle(picture) }
            case "filter": list.filter = HistoryFilter(topicId: DemoData.home, unreadOnly: true)
            case "empty": list.filter = HistoryFilter(topicId: DemoData.backups, unreadOnly: true, text: "disk")
            case "muted":
                model.engine.mute(DemoData.home, until: Date().addingTimeInterval(3600))
                list.filter = HistoryFilter(topicId: DemoData.home)
            case "undo":
                model.markRead(HistoryFilter())
                list.reload()
            case "topics":
                try? model.engine.update { $0.topics[0].inPanel = false }
                return write(AnyView(PanelTopicsList(engine: model.engine).background(windowBackground)), to: url)
            case "paused": model.pause(until: .distantFuture)
            default: break
            }
            let demoHeights: [String: CGFloat] = ["steps": 1150, "notice": 1030, "snoozed": 965]
            view = AnyView(RecentPanelView(list: list, height: demoHeights[state] ?? RecentPanelView.size.height,
                                           connection: state == "offline" ? .init(localized("Reconnecting…"), problem: .reconnecting) : .init(localized("Connected · 3 topics"))))
        case "--render-popups":
            return renderPopups(model, to: url)
        case "--render-menus":
            return (try? menus(model).write(to: url, atomically: true, encoding: .utf8)) != nil
        case "--render-history":
            let list = RecentList(history: model)
            if historyOpen, let message = list.messages.first { list.toggle(message) }
            view = AnyView(HistoryView(list: list).frame(width: 640, height: historyOpen ? 860 : 460).background(windowBackground))
        case "--render-publish":
            view = AnyView(PublishView(model: model, engine: model.engine, message: "Build logs from tonight's run.",
                                       files: ["build-482.log", "screenshot.png"].map { URL(fileURLWithPath: "/tmp/\($0)") })
                .frame(width: 500, height: 560).background(windowBackground))
        default:
            let tab = ProcessInfo.processInfo.environment["NTFYBAR_RENDER_TAB"] ?? "topics"
            let topics = model.engine.config.topics
            let topic = ProcessInfo.processInfo.environment["NTFYBAR_RENDER_TOPIC"].flatMap { l in topics.first { $0.label == l } } ?? topics.first
            let edits = SettingsEdits()
            edits.topicId = topic?.id
            if tab == "consent", let pkg = model.engine.pluginPackages.first(where: { $0.manifest != nil }) {
                view = AnyView(ConsentSheet(request: ConsentRequest(kind: .package(pkg)), onAllow: {}, onCancel: {}).background(windowBackground))
            } else if tab == "welcome" {
                view = AnyView(WelcomeView(onOpenSettings: {}, onDone: {}))
            } else if tab == "about-window" {
                view = AnyView(AboutView())
            } else if tab == "support" {
                view = AnyView(SupportPromptView(delivered: 128, actions: 12, since: nil, settled: true))
            } else if tab == "feedback" {
                let app = FeedbackApp(name: "NtfyBar", slug: "ntfybar", repo: "roypadina/NtfyBar", compiledEndpoint: "http://127.0.0.1:8787",
                                      diagnostics: { [localized("macOS notifications: allowed"), localized("Topics: \(3) (\(3) on)")] }, supporterNote: "")
                view = AnyView(FeedbackForm(model: FeedbackFormModel(app: app, kind: .bug)).frame(width: 500, height: 500).background(windowBackground))
            } else if tab == "topics-tall" || retentionExample, let t = topic {  // the whole editor, unscrolled
                let edit = TopicEdit(t)
                if retentionExample { edit.draft.retention.days = 1 }
                view = AnyView(ScrollViewReader { proxy in
                    TopicEditor(model: model, engine: model.engine, edit: edit, onRemove: {}) { _ in }
                        .task {
                            if retentionExample { proxy.scrollTo(localized("History"), anchor: .bottom) }
                        }
                }
                .frame(width: 523, height: retentionExample ? 300 : 1850).windowLook())
            } else if tab == "general-tall" {
                view = AnyView(GeneralTab(model: model, engine: model.engine, notifier: model.notifier, edits: edits).frame(width: 700, height: 1650).windowLook())
            } else if tab == "rules-tall", let r = model.engine.rules.rules.first {
                view = AnyView(RuleEditor(engine: model.engine, edit: RuleEdit(r), onRemove: {}) { _ in }.frame(width: 523, height: 900)
                    .windowLook())
            } else {
                // For this process only, never stored.
                UserDefaults.standard.setVolatileDomain([SettingsRoot.pageKey: tab, "AppleShowScrollBars": "WhenScrolling"], forName: UserDefaults.argumentDomain)
                if ProcessInfo.processInfo.environment["NTFYBAR_RENDER_NEW"] == "1" {  // after +
                    edits.add(\.newTopic, \.topicId) { TopicEdit(TopicConfig(serverId: model.engine.config.servers[0].id, topic: "", label: ""), isNew: true) }
                    edits.add(\.newServer, \.serverId) { ServerEdit(ServerConfig(url: "https://")) }
                    edits.add(\.newRule, \.ruleId) { RuleEdit(Rule(name: "New rule")) }
                }
                if ProcessInfo.processInfo.environment["NTFYBAR_RENDER_EDIT"] == "1", let topic, let server = model.engine.config.servers.first, let rule = model.engine.rules.rules.first {
                    edits.topic(topic.id) { TopicEdit(topic) }.draft.label += " 2"
                    edits.server(server.id) { ServerEdit(server) }.draft.url += "/2"
                    edits.rule(rule.id) { RuleEdit(rule) }.draft.name += " 2"
                }
                edits.plugins.section = ProcessInfo.processInfo.environment["NTFYBAR_RENDER_PLUGINS"] ?? "installed"
                return write(AnyView(SettingsRoot(model: model, edits: edits)), to: url, settingsWindow: true)
            }
        }
        return write(view, to: url)
    }

    private final class Offline: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
        override func stopLoading() {}
    }

    /// `--render-popups <dir>`: every pop-up style, a group, a Thread, and the feedback and support cards with their windows, with made-up messages.
    private static func renderPopups(_ model: AppModel, to dir: URL) -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func png(_ view: some View, _ name: String) -> Bool { write(AnyView(view.background(windowBackground)), to: dir.appendingPathComponent(name + ".png")) }
        func popup(_ contents: [PopupContent], _ style: AlertStyle?, open: Bool) -> some View {
            PopupView(feed: PopupFeed(contents.enumerated().map { i, c in var c = c; c.key = "k\(i)"; return PopupState(c, style: style) }),
                      perform: { _, _ in }, relayout: {}, forceOpen: open)
        }
        for style in AlertStyle.allCases {
            for u in PopupUrgency.allCases {
                for open in style.collapsed == nil ? [true] : [false, true] {
                    guard png(popup([PopupFixtures.content(u)], style, open: open), "\(style.rawValue)-\(u.rawValue)\(open ? "" : "-closed")") else { return false }
                }
            }
        }
        let rows = PopupFeed(PopupFixtures.group().map { PopupState($0) })
        rows.toggle(PopupFixtures.group()[2].key)
        var app = model.feedbackApp
        app.compiledEndpoint = "http://127.0.0.1:8787"
        func form(_ kind: FeedbackKind, _ phase: FeedbackFormModel.Phase? = nil) -> some View {
            let model = FeedbackFormModel(app: app, kind: kind)
            if let phase { model.phase = phase }
            return FeedbackForm(model: model).frame(width: 500)
        }
        if let picture = model.engine.history.message(topicId: DemoData.home, id: DemoData.pictureID) {
            let state = PopupState(PopupContent.forMessage(model.request(for: picture)))
            model.performer.watchPicture(state)
            guard png(PopupView(state: state, forceOpen: true), "saved-picture") else { return false }
        }
        return png(popup(PopupFixtures.thread(), .thread, open: true), "thread-three")
            && png(popup([PopupContent.flood(topicId: DemoData.builds, label: "Builds", count: 7)], .thread, open: true), "flood")
            && png(PopupView(feed: rows, perform: { _, _ in }, relayout: {}), "group")
            && png(FeedbackCardView(appName: "NtfyBar", accent: Theme.info, onAccent: Theme.onSignal), "feedback-card")
            && png(form(.bug), "feedback-bug") && png(form(.feature), "feedback-feature")
            && png(form(.bug, .sent(42, URL(string: "https://github.com/roypadina/NtfyBar/issues/42")!)), "feedback-sent")
            && png(SupportPromptView(delivered: 128, actions: 12, since: Date(timeIntervalSince1970: PopupFixtures.date), settled: true), "support-card")
    }

    /// `--render-menus <txt>`: the menus, line by line. A menu can't be drawn off screen.
    private static func menus(_ model: AppModel) -> String {
        func lines(_ menu: NSMenu, _ indent: String = "") -> [String] {
            menu.items.flatMap { item in
                [indent + (item.isSeparatorItem ? "---" : item.title + (item.isAlternate ? "  [Option]" : "") + (item.isEnabled ? "" : "  [grey]"))]
                    + (item.submenu.map { lines($0, indent + "    ") } ?? [])
            }
        }
        model.support.feedbackShowing = true
        model.support.showing = true
        let list = HistoryFilter(), messages = model.engine.history.recent(limit: 8)
        var out = ["# bell"] + lines(StatusItem.makeMenu(model))
        model.support.feedbackShowing = false
        model.support.showing = false
        model.pause(until: Date().addingTimeInterval(3600))
        out += ["# bell, paused"] + lines(StatusItem.makeMenu(model))
        for m in [messages[0], messages[2]] + messages.filter(\.sent) {
            out += ["# message"] + lines(MessageMenu.make(m, model: model, list: list, inPanel: true, copy: {}, delete: {}))
        }
        model.engine.mute(DemoData.home, until: Date().addingTimeInterval(200_000))
        out += ["# message, muted topic"] + lines(MessageMenu.make(messages[0], model: model, list: list, inPanel: true, copy: {}, delete: {}))
        return out.joined(separator: "\n") + "\n"
    }

    /// `--render-guide <dir>`: every tour and news page as `tour-<id>.png`, `tour-<id>-dark.png`, `news-<id>…`. The pictures
    /// carry their own made-up data; the throwaway config dir keeps anything else off the real one. Shows no window.
    static func renderGuide(to dir: URL) -> Bool {
        setenv("NTFYBAR_CONFIG_DIR", FileManager.default.temporaryDirectory.appendingPathComponent("ntfybar-render-\(UUID().uuidString)").path, 1)
        _ = NSApplication.shared
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func pages(_ list: [GuidePage], _ prefix: String, labels: [GuidePageLabel]? = nil) -> Bool {
            list.indices.allSatisfy { i in
                [false, true].allSatisfy { dark in
                    let model = GuideModel(pages: list, labels: labels, isNews: prefix == "news")
                    model.page = i
                    NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    let view = GuideView(model: model, close: {}).background(windowBackground)
                    return write(AnyView(view), to: dir.appendingPathComponent("\(prefix)-\(list[i].id)\(dark ? "-dark" : "").png"))
                }
            }
        }
        let ok = pages(GuideApp.tour, "tour")
            && pages(GuideApp.news, "news", labels: GuideApp.news.map { GuidePageLabel(badge: GuideSchedule.badge($0, seen: "0").text) })
        if ok { print("wrote \(dir.path)") }
        return ok
    }

    /// A real window paints this behind the tab strip and non-form areas; offscreen they'd be transparent.
    private static let windowBackground = Color(nsColor: .windowBackgroundColor)

    /// `settingsWindow`: the picture is the whole window, with its title bar.
    private static func write(_ root: AnyView, to url: URL, settingsWindow: Bool = false) -> Bool {
        let content = NSHostingView(rootView: settingsWindow ? AnyView(root.environment(\.controlActiveState, .key)) : root)
        content.frame.size = settingsWindow ? SettingsWindow.size : content.fittingSize
        let window = FrontWindow(contentRect: content.frame, styleMask: settingsWindow ? [.titled, .closable, .miniaturizable, .fullSizeContentView] : [.titled],
                                 backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = settingsWindow
        window.titleVisibility = settingsWindow ? .hidden : .visible
        window.contentView = content
        window.setContentSize(content.frame.size)
        let host = settingsWindow ? content.superview ?? content : content
        host.layoutSubtreeIfNeeded()
        // Let SwiftUI finish onAppear/state updates before drawing.
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try stripPNG(png).write(to: url)
            return true
        } catch {
            FileHandle.standardError.write(Data("NtfyBar: \(error.localizedDescription)\n".utf8))
            return false
        }
    }

    /// Never on screen, drawn as the front window of the front app: tinted switches, sharp text.
    private final class FrontWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var backingScaleFactor: CGFloat { 2 }
        @objc func _hasActiveAppearance() -> Bool { true }
        @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
        @objc func hasKeyAppearance() -> Bool { true }
        @objc func hasMainAppearance() -> Bool { true }
        @objc func _hasKeyAppearance() -> Bool { true }
        @objc func _hasMainAppearance() -> Bool { true }
    }

    /// Keeps only the IHDR, PLTE, tRNS, IDAT and IEND chunks.
    static func stripPNG(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        guard bytes.count > 8 else { return data }
        var out = Array(bytes[0..<8])
        var i = 8
        while i + 8 <= bytes.count {
            let size = Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
            let kind = String(decoding: bytes[(i + 4)..<(i + 8)], as: UTF8.self)
            let end = min(bytes.count, i + 12 + size)
            if ["IHDR", "PLTE", "tRNS", "IDAT", "IEND"].contains(kind) { out += bytes[i..<end] }
            i = end
        }
        return Data(out)
    }
}

/// Obviously fake demo content for renders. Topics are random-looking placeholders, the server is
/// ntfy.sh plus an example.com host — nothing real.
@MainActor
enum DemoData {
    static let builds = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
    static let home = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
    static let backups = UUID(uuidString: "00000000-0000-4000-8000-000000000003")!
    static let pictureID = "demo-picture"

    static func write(to store: ConfigStore, historyExamples: Bool = false, retentionExample: Bool = false) throws {
        var c = Config()
        let selfHosted = ServerConfig(url: "https://ntfy.example.com", auth: .token("tk_demo"))
        c.servers.append(selfHosted)
        var b = TopicConfig(id: builds, serverId: c.servers[0].id, topic: "ntfybar-9f3a1c7b2e", label: "CI builds")
        b.alerts = bands(.both, ["5": (0, "Basso"), "4": (0, "Basso")])
        b.command = CommandSettings(command: "say \"$NTFY_TITLE\"")
        var h = TopicConfig(id: home, serverId: selfHosted.id, topic: "ntfybar-4c81d0e6a2", label: "Home server")
        h.alerts = TopicConfig.defaultAlerts.mapValues { _ in AlertBand(show: .popup, timeoutSec: 0, sound: "Sosumi") }
        h.popup.level = .overFullScreen
        let k = TopicConfig(id: backups, serverId: c.servers[0].id, topic: "ntfybar-7b3e95f0c1", label: "Backups")
        c.topics = [b, h, k]
        c.publish.title = "Demo Mac"  // never the real computer name in a screenshot
        c.publish.lastTopicId = home
        try store.saveConfig(c)
        try store.saveRules(RulesFile(rules: [
            Rule(name: "Copy deploy URLs", topicIds: [builds],
                 conditions: [RuleStep("builtin.titleContains", ["needle": .string("deployed")]), RuleStep("builtin.hasClick")],
                 actions: [RuleStep("builtin.copy", ["what": .string("click")])])
        ]))
        let history = try HistoryStore(url: store.historyURL)
        let now = Int64(Date().timeIntervalSince1970)
        let earlyAfternoon = Calendar.current.date(bySettingHour: 14, minute: 15, second: 0, of: Date()) ?? Date()
        let demoStart = historyExamples ? Int64(earlyAfternoon.timeIntervalSince1970) : now
        for (i, m) in messages.enumerated() where !historyExamples || i < 4 {
            let tags = historyExamples && i == 0 ? ["warning"] : m.tags
            let n = NtfyMessage(id: "demo\(i)", time: demoStart - Int64(i) * 2700 - (i > 4 ? 86_400 : 0), topic: "demo", title: m.title, message: m.body,
                                priority: m.priority, tags: tags, click: m.click, contentType: "text/markdown")
            let raw = String(decoding: (try? JSONEncoder().encode(n)) ?? Data(), as: UTF8.self)
            history.insert(Message(topicId: m.topic, ntfy: n, receivedAt: Date(timeIntervalSince1970: TimeInterval(n.time)),
                                   isCatchUp: i == 3 && !historyExamples, read: i > 1 || (historyExamples && i == 0), raw: raw))
            let at = Date(timeIntervalSince1970: TimeInterval(n.time))
            for step in messageSteps(i, at: at) { history.addStep(step, topicId: m.topic, id: n.id) }
        }
        let start = Date(timeIntervalSince1970: TimeInterval(demoStart))
        let notices = NoticeHistory(url: store.directory.appendingPathComponent("notices.jsonl"))
        let files = start.addingTimeInterval(-7500)
        notices.beginNow(NoticeEntry(kind: "files", title: "Files saved", refs: ["folder": EffectPerformer.folderRef(c.downloadFolder)],
                                     steps: [NoticeStep(at: files, what: .shown, who: .app, code: "banner"),
                                             NoticeStep(at: files.addingTimeInterval(20), what: .acted, who: .you, code: "folder")]))
        notices.presentNow(NoticeEntry(kind: "history", title: "NtfyBar started a new message history"), code: "banner",
                           at: start.addingTimeInterval(-9000))
        if retentionExample {
            // The oldest CI fixture and these eleven exceed the draft’s one-day limit.
            for i in 1...11 {
                let n = NtfyMessage(id: "old\(i)", time: now - Int64(86_400 * (i + 1)), topic: "demo", title: "Old message", message: "")
                history.insert(Message(topicId: builds, ntfy: n, receivedAt: Date(timeIntervalSince1970: TimeInterval(n.time)),
                                       isCatchUp: false, read: true, raw: "{}"))
            }
        }
        if historyExamples { return }
        let picture = NtfyMessage(id: pictureID, time: now - 60, topic: h.topic, title: "A photo from home", message: "",
                                  attachment: NtfyAttachment(name: "photo.png", url: "https://example.com/photo.png", type: "image/png"))
        let sent = NtfyMessage(id: "demo-sent", time: now - 120, topic: h.topic, title: c.publish.title, message: "Thanks for the update.")
        for n in [picture, sent] {
            history.insert(Message(topicId: home, ntfy: n, receivedAt: Date(timeIntervalSince1970: TimeInterval(n.time)),
                                   isCatchUp: false, sent: n.id == sent.id,
                                   raw: String(decoding: try JSONEncoder().encode(n), as: UTF8.self)))
        }
        if let bitmap = CGContext(data: nil, width: 640, height: 320, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            bitmap.setFillColor(red: 0.53, green: 0.73, blue: 0.86, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: 0, width: 640, height: 320))
            bitmap.setFillColor(red: 0.99, green: 0.91, blue: 0.68, alpha: 1)
            bitmap.fillEllipse(in: CGRect(x: 455, y: 205, width: 72, height: 72))
            bitmap.setFillColor(red: 0.22, green: 0.41, blue: 0.43, alpha: 1)
            bitmap.move(to: CGPoint(x: 0, y: 60))
            bitmap.addLines(between: [CGPoint(x: 0, y: 60), CGPoint(x: 166, y: 244), CGPoint(x: 310, y: 110),
                                      CGPoint(x: 405, y: 191), CGPoint(x: 640, y: 51), CGPoint(x: 640, y: 0), .zero])
            bitmap.closePath()
            bitmap.fillPath()
            if let image = bitmap.makeImage() {
                try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                    .write(to: store.directory.appendingPathComponent("photo.png"))
            }
        }
    }

    private static func messageSteps(_ index: Int, at: Date) -> [NoticeStep] {
        let shown = NoticeStep(at: at, what: .shown, who: .app, code: "popup")
        switch index {
        case 0:
            let snoozed = at.addingTimeInterval(60), back = snoozed.addingTimeInterval(900)
            return [shown, NoticeStep(at: snoozed, what: .snoozed, who: .you, until: back),
                    NoticeStep(at: back, what: .shownAgain, who: .app),
                    NoticeStep(at: back.addingTimeInterval(20), what: .timedOut, who: .app),
                    NoticeStep(at: at.addingTimeInterval(1500), what: .acted, who: .you, code: "opened")]
        case 1: return [shown, NoticeStep(at: at.addingTimeInterval(20), what: .timedOut, who: .app)]
        case 2: return [NoticeStep(at: at, what: .notShown, who: .app, code: "muted")]
        case 3: return [NoticeStep(at: at, what: .runFailed, who: .rule, code: "command")]
        default: return []
        }
    }

    /// Five bands showing `show` (20 s, no sound), with per-priority (timeout, sound) overrides.
    private static func bands(_ show: AlertBand.Show, _ overrides: [String: (Int, String)]) -> [String: AlertBand] {
        Dictionary(uniqueKeysWithValues: TopicConfig.priorities.map { p in
            let o = overrides[String(p)]
            return (String(p), AlertBand(show: show, timeoutSec: o?.0 ?? 20, sound: o?.1))
        })
    }

    private static var messages: [(topic: UUID, title: String, body: String, priority: Int, tags: [String], click: String?)] {
        [
            (home, "Disk almost full", "Volume 1 is at **94%**. The nightly snapshot may fail.", 5, ["warning", "nas"], "https://example.com/storage"),
            (builds, "main deployed", "Build #482 passed and went live in 3 m 12 s.", 3, ["white_check_mark"], "https://example.com/builds/482"),
            (backups, "Backup finished", "1,204 files, 3.1 GB, no errors.", 2, ["floppy_disk"], nil),
            (home, "Door sensor offline", "Front door sensor hasn't reported for 15 minutes.", 4, ["door"], nil),
            (builds, "Tests failed on feature-branch", "2 of 318 tests failed: SyncTests.testRetry, SyncTests.testBackoff.", 4, ["x"], "https://example.com/builds/481"),
            (home, "Water leak sensor is dry again", "The kitchen sensor reported dry for 30 minutes.", 3, ["droplet"], nil),
            (backups, "Offsite copy finished", "412 GB in 3 h 12 min, `0 errors`.", 2, ["floppy_disk"], nil),
            (builds, "Nightly build passed", "All 318 tests passed in 6 m 40 s.", 3, ["white_check_mark"], "https://example.com/builds/480")
        ]
    }

    static func popupRequest(_ engine: Engine) -> PopupRequest {
        let n = NtfyMessage(id: "demo-popup", time: Int64(Date().timeIntervalSince1970), topic: "demo", title: "Disk almost full",
                            message: "Volume 1 is at **94%**. The nightly snapshot may fail — free up space or extend the volume.",
                            priority: 5, tags: ["warning", "nas"], click: "https://example.com/storage",
                            actions: [NtfyAction(action: "view", label: "Open dashboard", url: "https://example.com/storage"),
                                      NtfyAction(action: "http", label: "Start cleanup", url: "https://example.com/api/cleanup", clear: true)],
                            contentType: "text/markdown")
        let m = Message(topicId: home, ntfy: n, receivedAt: Date(), isCatchUp: false, raw: "{}")
        let s = engine.config.topic(home)?.popup.settings(timeoutSec: 0) ?? PopupSettings()
        return PopupRequest(message: m, label: "Home server", settings: s)
    }
}

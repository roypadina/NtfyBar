import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

/// The app's side of the guide kit (GuideState.swift + GuideWindow.swift are vendored and identical everywhere): the
/// adapter, the pages and their pictures. A change users can see updates this file in the same change: a `news` page
/// stamped NEXT (or, for a feature that has one, an updated stamp of NEXT plus a changed line), every `tour` page
/// that describes it, and the CHANGELOG.
@MainActor
enum GuideApp {
    static let name = "NtfyBar"
    /// The shared look with the app's accent: the guide window's colours.
    static let theme = Theme.look
    /// The app's site page, else its GitHub releases.
    static let releaseNotes = URL(string: "https://apps.roypadina.synology.me/apps/ntfybar/")!
    /// Marketing version (CFBundleShortVersionString).
    static var version: String { SupportPrompt.appVersion }
    /// Other windows the guide waits for: Welcome, the Ko-fi card, a sheet or alert, a shortcut being recorded.
    /// Popups don't count: one set to stay would hold the guide back forever.
    static var isBusy: Bool {
        WelcomeWindow.isShowing || AppModel.shared.support.showing || AppModel.shared.support.feedbackShowing || AppModel.shared.hotkeys.isRecording
            || NSApp.windows.contains { $0.attachedSheet != nil }
    }
    /// Like every other NtfyBar window: Dock icon while open, brought to the front.
    static func present(_ window: NSWindow) {
        AccessoryWindows.shared.show(window)
    }

    /// A release with Added/Changed entries that deliberately gets no What's New page: set to that version.
    static let reviewedFor = "1.18.0"
    /// A release whose fixes nobody can notice leaves the fixes page alone: set to that version.
    static let fixesReviewedFor = "1.16.1"

    static let tour: [GuidePage] = [
        GuidePage(tour: "menu-bar", introduced: "1.10.0", updated: "1.16.0", changed: "A click opens a panel of recent messages; right-click for the menu.",
                  title: "NtfyBar lives in the menu bar",
                  text: "Click the bell to see your recent messages, with Copy, Mark Read and more on each. Right-click or Control-click it for the menu, which also has this guide. The number next to the bell counts unread messages.",
                  picture: "The bell's panel with two unread messages and a read one, each with its actions.", art: .recentPanel),
        GuidePage(tour: "topics", introduced: "1.10.0", updated: "1.17.0", changed: "Discard Edit drops an unsaved edit of a topic, a server or a rule.",
                  title: "Add the topics you follow",
                  text: "In Settings › Topics, click + and give the topic a label, its server and its name, the same one your phone or scripts use. Random makes a name that is hard to guess. In a saved topic, Discard Edit drops an unsaved edit.",
                  picture: "Settings, Topics: a Builds topic with its label, server and topic name.", art: .topics),
        GuidePage(tour: "plan", introduced: "1.10.0",
                  title: "Choose what each message does",
                  text: "Under When a message arrives, Show picks a macOS notification, NtfyBar's popup, both or nothing, then how long the popup stays and its sound. Handle important messages differently gives priority 4 and 5 their own plan.",
                  picture: "A topic's plan: notification and popup for 20 seconds, important messages stay with a sound.", art: .plan),
        GuidePage(tour: "popup", introduced: "1.10.0", updated: "NEXT", changed: "Use Copy for Agent to take a received message into an agent session.",
                  title: "Popups you can act on",
                  text: "Point at a small popup or click it to open it. Drag it to move it. Snooze brings an unread message back later. Use Copy for Agent to copy a prompt, or look under Snooze or More when space is tight.",
                  picture: "An urgent popup from the Home topic with Open dashboard, Copy and Dismiss buttons.", art: .popup),
        GuidePage(tour: "popup-style", introduced: "1.11.0", updated: "1.12.0", changed: "Several popups at once now share one panel; click a row to open it.",
                  title: "Choose how popups look",
                  text: "Min, low and default messages gather in one Thread of chat bubbles, grouped by topic; a high or urgent one pops up as a Hairline card. Several at once share one panel, a row each. Settings › General › Popup style changes each priority.",
                  picture: "An urgent Hairline card above a Thread with two topics, next to the Popup style settings.", art: .styleCases),
        GuidePage(tour: "shortcuts", introduced: "1.10.0",
                  title: "Shortcuts that work in any app",
                  text: "In Settings › Topics › Shortcuts, a topic can have Copy latest message, Run command on latest message and Send clipboard to this topic. Click Record Shortcut, then press the keys.",
                  picture: "A topic's three shortcuts and the notification after Copy latest message.", art: .shortcuts),
        GuidePage(tour: "rules-plugins", introduced: "1.10.0",
                  title: "Rules and plugins do more",
                  text: "Settings › Rules holds exceptions: when a message matches, also or instead copy, open a link or run a command. Settings › Plugins › Available lists plugins from the marketplace after you click Refresh.",
                  picture: "Settings, Plugins, Available: one plugin to install and one bundled with NtfyBar.", art: .plugins),
        GuidePage(tour: "history", introduced: "1.10.0", updated: "NEXT", changed: "Click a message to see what happened to it.",
                  title: "Your messages are in History",
                  text: "The bell's panel shows the newest messages, and its History button opens the window with all of them. Click a message for its buttons and everything that happened to it. Pick a topic or search titles, messages, topics and file names.",
                  picture: "The History window with three messages from the Home, Builds and Alerts topics.", art: .history)
    ]

    /// What's New pages, one per feature worth showing after an update. At most twelve: the oldest goes.
    static let news: [GuidePage] = [
        GuidePage(news: "alert-styles", introduced: "1.11.0",
                  title: "New alert styles",
                  text: "Popups now come in four styles. Thread gathers messages in one panel of chat bubbles, grouped by topic. Hairline is a flat card; Capsule and Island stay small until you point at or click them.",
                  picture: "A Thread with two topics beside an Island, a Capsule and a Hairline card.", art: .styles, guide: "popup-style"),
        GuidePage(news: "style-per-case", introduced: "1.11.0",
                  title: "A style for each case",
                  text: "Min, low and default messages share one Thread; high and urgent ones still pop up alone. Change any priority in Settings › General › Popup style, with Preview and Restore Defaults.",
                  picture: "An urgent Hairline card above a Thread with two topics, next to the Popup style settings.", art: .styleCases, guide: "popup-style"),
        GuidePage(news: "group-block", introduced: "1.12.0",
                  title: "Several popups at once, one group",
                  text: "Several popups at once share one panel where the first one appeared, newest first, a row each. Click a row to open it; urgent rows start open. Messages in a group, in Settings › General › Popup style, can keep every row open.",
                  picture: "A group of four messages: three high rows closed and an urgent row open with its buttons.", art: .groupBlock, guide: "popup-style"),
        GuidePage(news: "recent-panel", introduced: "1.16.0",
                  title: "Recent messages, one click away",
                  text: "Click the bell for your newest messages. Copy one, mark it read, mute its topic or delete it from its card, or click it to read it all. Settings › General chooses the topics listed. The menu is now a right click on the bell.",
                  picture: "The bell's panel with two unread messages and a read one, each with its actions.", art: .recentPanel, guide: "menu-bar"),
        GuidePage(news: "languages", introduced: "1.17.0",
                  title: "NtfyBar in Simplified Chinese",
                  text: "The app, this guide and the bundled plugins are now also in Simplified Chinese. NtfyBar follows your Mac's language. To choose one only for NtfyBar, open System Settings › General › Language & Region › Applications.",
                  picture: "The language list for apps, with NtfyBar set to Simplified Chinese.", art: .language),
        GuidePage(news: "send-files", introduced: "1.18.0",
                  title: "Send files from Finder",
                  text: "Right-click files in Finder and choose Send with NtfyBar, under Services. Publish opens with them filled in, and nothing goes out before you click Send. Settings › General › Sending says where to switch it on or off.",
                  picture: "Finder's menu for two files, with Send with NtfyBar chosen.", art: .sendFiles),
        GuidePage(news: "saved-files", introduced: "1.18.0",
                  title: "One notification for several files",
                  text: "Files that arrive together now show one notification, with Open folder. A downloaded picture appears in its popup. Settings › General › Received files chooses the folder, and the bell's menu opens it.",
                  picture: "A notification that says 3 files saved, above the setting for the download folder.", art: .savedFiles),
        GuidePage(news: "command-line", introduced: "1.18.0",
                  title: "Use NtfyBar from Terminal",
                  text: "Find the setup line in Settings › General › Command line. Use ntfybar to check status, change settings or prepare a message. Allow commands to read or send messages in Settings › Topics › Command line.",
                  picture: "A terminal showing the status command above the topic's two command permissions.", art: .commandLine),
        GuidePage(news: "update-notices", introduced: "1.19.0",
                  title: "Update choices and movable pop-ups",
                  text: "Choose when to hear about updates in Settings. Drag a pop-up to move it. Use Snooze to bring an unread message back later.",
                  picture: "A message pop-up.", art: .popup, guide: "popup"),
        GuidePage(news: "copy-for-agent", introduced: "NEXT",
                  title: "Copy for Agent",
                  text: "Copy a prompt about a received message and paste it into an agent session you already have open. Find Copy for Agent in popups and message menus.",
                  picture: "A received message popup with the Copy for Agent button.", art: .copyForAgent, guide: "popup"),
        GuidePage(news: "message-steps", introduced: "NEXT",
                  title: "See what happened to each message",
                  text: "Open a message in the bell's panel or in History. It shows when its pop-up came, was snoozed or closed by itself, what you did, or why it was not shown. NtfyBar's own notices are there too.",
                  picture: "An open message with the steps: shown, snoozed for 15 minutes, shown again, opened.", art: .messageSteps, guide: "history"),
        GuidePage(news: "fixes", introduced: "1.15.1", updated: "NEXT", changed: "Lists the fixes in this update",
                  title: "Fixes in this update",
                  text: "A message you deleted just before you cleared the history no longer comes back with Undo. Undo of Mark Read no longer changes messages that arrived later.",
                  picture: "The bell's menu.", art: .menuBar)
    ]
}

/// One picture per page; a What's New page adds its case here and its view in `GuidePicture`.
enum GuideArt: CaseIterable { case menuBar, recentPanel, topics, plan, popup, shortcuts, plugins, history, styles, styleCases, groupBlock, language, sendFiles, savedFiles, commandLine, copyForAgent, messageSteps }

/// One page's picture: NtfyBar's own views (popup, History row, sidebar row, pill) with made-up, fixed data, or a
/// drawn copy of a menu or form with the app's real labels. Never the user's config, inert, fits 512 × 250.
struct GuidePicture: View {
    let art: GuideArt

    var body: some View {
        switch art {
        case .menuBar: menuBar
        case .recentPanel: recentPanel
        case .topics: topics
        case .plan: plan
        case .popup: popup
        case .shortcuts: shortcuts
        case .plugins: plugins
        case .history: history
        case .styles: styles
        case .styleCases: styleCases
        case .groupBlock: groupBlock
        case .language: language
        case .sendFiles: sendFiles
        case .savedFiles: savedFiles
        case .commandLine: commandLine
        case .copyForAgent: copyForAgent
        case .messageSteps: messageSteps
        }
    }

    // MARK: made-up data

    private static let time = Date(timeIntervalSince1970: 1_796_000_000)
    private static let builds = UUID(uuidString: "00000000-0000-4000-8000-0000000000b1")!
    private static let home = UUID(uuidString: "00000000-0000-4000-8000-0000000000b2")!
    private static let alerts = UUID(uuidString: "00000000-0000-4000-8000-0000000000b3")!

    private static func message(_ topic: UUID, _ id: String, minutesAgo: Int, title: String, body: String, priority: Int,
                                tags: [String], read: Bool, actions: [NtfyAction]? = nil) -> Message {
        let n = NtfyMessage(id: id, time: Int64(time.timeIntervalSince1970) - Int64(minutesAgo * 60), topic: "demo", title: title,
                            message: body, priority: priority, tags: tags, actions: actions, contentType: "text/markdown")
        return Message(topicId: topic, ntfy: n, receivedAt: Date(timeIntervalSince1970: TimeInterval(n.time)), isCatchUp: false,
                       read: read, raw: "{}")
    }

    // MARK: pictures

    static func menuBarTime(language: String = Bundle.main.preferredLocalizations.first ?? "en") -> String {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.locale = Locale(identifier: language.hasPrefix("en") ? "en_US_POSIX" : language)
        if language.hasPrefix("en") { formatter.dateFormat = "EEE h:mm" } else { formatter.setLocalizedDateFormatFromTemplate("EEEHmm") }
        return formatter.string(from: Date(timeIntervalSince1970: 380_460))  // l10n: Monday at 9:41 UTC
    }

    private var menuBar: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 14) {
                Image(systemName: "wifi")
                HStack(spacing: 3) { Image(systemName: "bell"); Text("2") }
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                Text(Self.menuBarTime())
            }
            .font(.system(size: 13))
            .padding(.horizontal, 12).frame(height: 24)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .background(.bar)
            VStack(alignment: .leading, spacing: 0) {
                menuRow(localized("Connected · 3 topics"), dim: true)
                menuRow(localized("Recent"), submenu: true)
                menuRow(localized("Publish…"))
                menuRow(localized("History…"))
                Divider().padding(.vertical, 3)
                menuRow(localized("Check for Updates…"))
                menuRow(localized("Settings…"), key: "⌘,")
                Divider().padding(.vertical, 3)
                menuRow(localized("About NtfyBar"))
                menuRow(localized("NtfyBar Guide"), highlighted: true)
            }
            .padding(5)
            .frame(width: 230)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .padding(.trailing, 60)
        }
        .padding(.top, 8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var recentPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                PDChip(localized("All"), chosen: true)
                PDChip(RecentPanelView.unreadChip, count: 2, chosen: false)
                Spacer()
                PDChip(localized("All Topics"), chosen: false, chevron: true)
            }
            panelRow(Self.message(Self.home, "p1", minutesAgo: 5, title: localized("Disk almost full"), body: localized("Volume 1 is at 94%."), priority: 5, tags: ["warning"], read: false), localized("Home"))
            panelRow(Self.message(Self.builds, "p2", minutesAgo: 50, title: localized("main deployed"), body: localized("Build #482 passed and went live."), priority: 3, tags: ["white_check_mark"], read: false), localized("Builds"))
            panelRow(Self.message(Self.alerts, "p3", minutesAgo: 95, title: localized("Backup finished"), body: localized("1,204 files, no errors."), priority: 2, tags: ["floppy_disk"], read: true), localized("Alerts"))
        }
        .padding(12)
        .frame(width: 430)
        .background(Theme.look.window, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
        .environment(\.pdTheme, Theme.look)
        .fixedSize().scaleEffect(0.7).frame(width: 320, height: 240)
        .allowsHitTesting(false)
    }

    private func panelRow(_ m: Message, _ label: String) -> some View {
        let content = PopupContent.forMessage(PopupRequest(message: m, label: label, settings: PopupSettings()))
        return RecentRow(message: m, label: label, state: PopupState(content, style: .hairline), isOpen: false, perform: { _, _ in }, setRead: { _ in }, menu: { NSMenu() }) {}
    }

    private func menuRow(_ title: String, key: String? = nil, submenu: Bool = false, dim: Bool = false,
                         highlighted: Bool = false) -> some View {
        HStack {
            Text(title).foregroundStyle(highlighted ? AnyShapeStyle(Theme.look.onAccent) : dim ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            Spacer()
            if let key { Text(key).foregroundStyle(highlighted ? AnyShapeStyle(Theme.look.onAccent) : AnyShapeStyle(.secondary)) }
            if submenu { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8).frame(height: 20)
        .background(highlighted ? Theme.look.accent : .clear, in: RoundedRectangle(cornerRadius: 4))
    }

    private var topics: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                SidebarRow(icon: "bell.fill", title: localized("Builds"), subtitle: localized("Notification + popup · high and up: Popup, stays"))
                    .padding(.horizontal, 6).frame(maxWidth: .infinity, alignment: .leading).frame(height: SidebarRow.height)
                    .overlay(RoundedRectangle(cornerRadius: PDRadius.chip, style: .continuous).strokeBorder(Theme.look.accent, lineWidth: 2))
                SidebarRow(icon: "bell.fill", title: localized("Home"), subtitle: localized("Popup, stays")).padding(.horizontal, 6).frame(height: SidebarRow.height)
                SidebarRow(icon: "bell.fill", title: localized("Alerts"), subtitle: localized("Notification")).padding(.horizontal, 6).frame(height: SidebarRow.height)
                Spacer()
                HStack(spacing: 12) { Image(systemName: "plus"); Image(systemName: "minus") }
                    .font(.body.weight(.medium)).padding(.leading, 6)
            }
            .padding(8)
            .frame(width: 190)
            .environment(\.pdTheme, Theme.look)
            Divider()
            form {
                Text("Subscription").font(.headline).padding(.bottom, 2)
                formRow(localized("Label")) { Text("Builds") }
                formRow(localized("Server")) { Text(verbatim: "ntfy.example.com") }
                formRow(localized("Topic")) {
                    HStack(spacing: 6) {
                        Text(verbatim: "builds-7f3k9q2x").font(.system(.body, design: .monospaced))
                        Text("Random").padding(.horizontal, 8).padding(.vertical, 1)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                formRow(localized("Enabled")) { switchOn }
            }
        }
        .frame(width: 480, height: 220)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    private var plan: some View {
        form(spacing: 3) {
            Text("When a message arrives").font(.headline)
            formRow(localized("Show")) { popUp(localized("Notification and popup")) }
            formRow(localized("Close the popup after")) { popUp(localized("20 s")) }
            formRow(localized("Sound")) { popUp(localized("None")) }
            formRow(localized("Handle important messages differently")) { switchOn }
            Text("Important messages").font(.headline).padding(.top, 6)
            formRow(localized("Priority")) { popUp(localized("High and urgent (4–5)")) }
            formRow(localized("Show")) { popUp(localized("NtfyBar's popup")) }
            formRow(localized("Close the popup after")) { popUp(localized("Stays")) }
            formRow(localized("Sound")) { popUp("Basso") }
        }
        .font(.callout)
        .frame(width: 440)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    private var language: some View {
        form(spacing: 8) {
            Text("Applications").font(.headline)
            HStack(spacing: 8) {
                Image(nsImage: PDApp.icon ?? NSApp.applicationIconImage).resizable().frame(width: 28, height: 28)
                formRow("NtfyBar") { popUp("简体中文") }
            }
        }
        .frame(width: 440)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    private var sendFiles: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 10) {
                ForEach(["notes.txt", "photo.jpg"], id: \.self) { name in
                    VStack(spacing: 3) {
                        Image(systemName: name.hasSuffix("txt") ? "doc.text.fill" : "photo.fill").font(.system(size: 34)).foregroundStyle(Theme.look.accent)
                        Text(verbatim: name).font(.caption).padding(.horizontal, 6).padding(.vertical, 1)
                            .foregroundStyle(Theme.look.onAccent).background(Theme.look.accent, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                menuRow(localized("Open"))
                menuRow(localized("Copy"))
                Divider().padding(.vertical, 3)
                menuRow(localized("Services"), submenu: true)
                menuRow(localized("Send with NtfyBar"), highlighted: true).padding(.leading, 14)
            }
            .padding(5).frame(width: 250)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .padding(.top, 18)
        }
    }

    private var commandLine: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "terminal")
                Text(verbatim: "ntfybar status --json").font(PDType.code)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            PDGroup(localized("Command line")) {
                PDToggle(localized("Commands may read its messages"), isOn: .constant(false))
                PDToggle(localized("Commands may send to it"), isOn: .constant(true))
            }
        }
        .padding(16)
        .frame(maxWidth: 420)
        .tint(Theme.look.accent)
        .allowsHitTesting(false)
    }

    private var savedFiles: some View {
        VStack(spacing: 14) {
            notification(title: localized("\(3) files saved"))
            form {
                Text("Received files").font(.headline)
                formRow(localized("Save them to")) {
                    HStack(spacing: 6) {
                        Text(verbatim: "~/Downloads/NtfyBar").foregroundStyle(.secondary)
                        Text("Change…").padding(.horizontal, 8).padding(.vertical, 1).background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
            }
            .frame(width: 440)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
        }
    }

    /// A real popup with made-up messages (several = a Thread), as it first appears (compact styles closed) or open;
    /// transparent inset cropped, scaled, inert.
    static func popup(_ contents: [PopupContent], style: AlertStyle, open: Bool = false, scale: CGFloat,
                      configure: (PopupState) -> Void = { _ in }) -> some View {
        let feed = PopupFeed(contents.map { PopupState($0, style: style) })
        feed.items.forEach(configure)
        feed.attached = true
        let view = PopupView(feed: feed, perform: { _, _ in }, relayout: {}, forceOpen: open)
        let height = open || style.collapsed == nil
            ? NSHostingView(rootView: view).fittingSize.height - style.inset  // the card, laid out open, without its inset
            : style.collapsed!.height
        return view
            .padding(.horizontal, -style.inset).padding(.bottom, -style.inset)
            .frame(width: AlertStyle.width, height: height, alignment: .top)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: AlertStyle.width * scale, height: height * scale, alignment: .topLeading)
            .allowsHitTesting(false)
    }

    static func popup(_ u: PopupUrgency, style: AlertStyle? = nil, open: Bool = false, scale: CGFloat) -> some View {
        popup([PopupFixtures.content(u)], style: style ?? u.defaultStyle, open: open, scale: scale)
    }

    private var messageSteps: some View {
        let message = Self.message(Self.home, "steps", minutesAgo: 30, title: localized("Disk almost full"),
                                   body: localized("Volume 1 is at 94%."), priority: 5, tags: ["warning"], read: true)
        let back = message.date.addingTimeInterval(960)
        let steps = [NoticeStep(at: message.date, what: .shown, who: .app, code: "popup"),
                     NoticeStep(at: message.date.addingTimeInterval(60), what: .snoozed, who: .you, until: back),
                     NoticeStep(at: back, what: .shownAgain, who: .app),
                     NoticeStep(at: back.addingTimeInterval(60), what: .acted, who: .you, code: "opened")]
        return VStack(alignment: .leading, spacing: 8) {
            HistoryRow(message: message, label: localized("Home"))
            HistoryTimelineBox(entry: NoticeEntry(kind: "", title: "", steps: steps)).padding(.leading, 38)
        }
        .padding(10)
        .frame(width: 400)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }
    private var copyForAgent: some View {
        let demo = PopupFixtures.message(localized("Home"), title: localized("Backup failed"),
                                         body: localized("The nightly backup stopped after 3 of 12 files."), priority: 4)
        return Self.popup([demo], style: .hairline, scale: 0.9) {
            $0.snooze = { _ in }
            $0.copyForAgent = { false }
        }
    }

    private func caption(_ text: String) -> some View {
        // The look's ink, not .secondary: the system style renders soft in these pictures.
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.look.ink)
    }

    /// What's New hero: a Thread beside one popup in each other style as it first appears, each with its name.
    private var styles: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                caption(localized("Thread · chat bubbles, grouped by topic"))
                Self.popup(PopupFixtures.thread(), style: .thread, scale: 0.44)
            }
            VStack(alignment: .leading, spacing: 9) {
                ForEach([(AlertStyle.island, PopupUrgency.low, localized("Island · a small tab")), (.capsule, .normal, localized("Capsule · a pill that opens")),
                         (.hairline, .urgent, localized("Hairline · a flat card"))], id: \.0) { style, u, line in
                    VStack(alignment: .leading, spacing: 4) {
                        caption(line)
                        Self.popup(u, style: style, scale: 0.42)
                    }
                }
            }
        }
    }

    /// The default ladder (high and urgent alone, the lower cases in one Thread) beside the real Popup style settings.
    private var styleCases: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                caption(localized("High and urgent · Hairline, alone"))
                Self.popup(.urgent, scale: 0.3)
                caption(localized("Min, low and default · one Thread")).padding(.top, 5)
                Self.popup(PopupFixtures.thread(), style: .thread, scale: 0.3)
            }
            PopupStyleSection(styles: .constant([:]))
                .environment(\.pdTheme, Theme.look)
                .frame(width: 400, height: 262, alignment: .top)
                .clipped()
                .scaleEffect(0.66, anchor: .topLeading)
                .frame(width: 400 * 0.66, height: 262 * 0.66, alignment: .topLeading)
                .allowsHitTesting(false)
        }
        .padding(.leading, 12)  // off the picture's edge
        .frame(maxWidth: 512)
    }

    /// Four high and urgent messages at once: one panel, the urgent row open.
    private var groupBlock: some View {
        let feed = PopupFeed(PopupFixtures.group().prefix(4).map { PopupState($0) })
        let view = PopupView(feed: feed, perform: { _, _ in }, relayout: {})
        let height = NSHostingView(rootView: view).fittingSize.height
        let scale = min(0.7, 240 / height)
        return view
            .frame(width: AlertStyle.width, height: height, alignment: .top)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: AlertStyle.width * scale, height: height * scale, alignment: .topLeading)
            .allowsHitTesting(false)
    }

    private var popup: some View {
        let m = Self.message(Self.home, "guide-popup", minutesAgo: 0, title: localized("Disk almost full"),
                             body: localized("Volume 1 is at **94%**. The nightly snapshot may fail."), priority: 5, tags: ["warning"], read: false,
                             actions: [NtfyAction(action: "view", label: localized("Open dashboard"), url: "https://example.com/storage")])
        var settings = PopupSettings()
        settings.showOpen = false
        let content = PopupContent.forMessage(PopupRequest(message: m, label: localized("Home"), settings: settings))
        let state = PopupState(content, style: .hairline)
        state.snooze = { _ in }
        return PopupView(state: state)
            .scaleEffect(0.8)
            .frame(width: 420, height: 200)
    }

    private var shortcuts: some View {
        VStack(spacing: 14) {
            form {
                Text("Shortcuts").font(.headline)
                formRow(HotkeyAction.copyLatest.title) { keys("ctrl+opt+cmd+l") }
                formRow(HotkeyAction.runLatest.title) { keys(nil) }
                formRow(HotkeyAction.sendClipboard.title) { keys("ctrl+opt+cmd+v") }
            }
            .frame(width: 440)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
            notification(title: localized("Copied: main deployed"))
        }
    }

    private func keys(_ text: String?) -> some View {
        Text(text.flatMap { Hotkey($0)?.symbols } ?? localized("Record Shortcut"))
            .padding(.horizontal, 8).padding(.vertical, 1)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
    }

    /// A macOS notification banner as NtfyBar posts one: the app's name, then the title.
    private func notification(title: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "bell.fill").font(.title3).foregroundStyle(Theme.look.onAccent)
                .frame(width: 32, height: 32).background(Theme.look.accent, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 1) {
                Text("NtfyBar").font(.caption).foregroundStyle(.secondary)
                Text(title).font(.callout.weight(.semibold))
            }
            Spacer()
        }
        .padding(10)
        .frame(width: 320)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator))
    }

    private var plugins: some View {
        form {
            HStack {
                Text("Refresh").padding(.horizontal, 8).padding(.vertical, 1)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                Spacer()
            }
            plugin(localized("Reply Buttons"), localized("Popup with up to three buttons; each sends its own reply to a topic you choose."), localized("Asks for: \(["ui", "publish"].joined(separator: localized(", ")))"))
            plugin(localizedPlugin("Repeat & Burst"), localized("Conditions on a topic's recent history."), localized("Asks for: \("history.read")"), bundled: true)
        }
        .frame(width: 460)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    private func plugin(_ name: String, _ about: String, _ asks: String, bundled: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 6) {
                Text(name).fontWeight(.medium)
                Text(verbatim: "1.0.0").foregroundStyle(.secondary)
                Spacer()
                if bundled {
                    Text("Bundled with NtfyBar").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Install…").padding(.horizontal, 8).padding(.vertical, 1)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                }
            }
            Text(about).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(asks).font(.caption).foregroundStyle(.secondary)
            Text("From the official marketplace").font(.caption).foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }

    private var history: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                popUp(localized("All topics"))
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    Text("Search").foregroundStyle(.tertiary)
                    Spacer()
                }
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(.background, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.separator))
            }
            .padding(8)
            Divider()
            VStack(spacing: 2) {
                HistoryRow(message: Self.message(Self.home, "h1", minutesAgo: 5, title: localized("Disk almost full"),
                                                 body: localized("Volume 1 is at 94%."), priority: 5, tags: ["warning"], read: false), label: localized("Home"))
                HistoryRow(message: Self.message(Self.builds, "h2", minutesAgo: 50, title: localized("main deployed"),
                                                 body: localized("Build #482 passed and went live."), priority: 3, tags: ["white_check_mark"],
                                                 read: false), label: localized("Builds"))
                HistoryRow(message: Self.message(Self.alerts, "h3", minutesAgo: 95, title: localized("Backup finished"),
                                                 body: localized("1,204 files, no errors."), priority: 2, tags: ["floppy_disk"], read: true), label: localized("Alerts"))
            }
            .padding(8)
        }
        .frame(width: 470)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
    }

    // MARK: form parts

    private func form<Content: View>(spacing: CGFloat = 7, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: spacing, content: content).padding(12)
    }

    private func formRow<Value: View>(_ label: String, @ViewBuilder _ value: () -> Value) -> some View {
        HStack {
            Text(label)
            Spacer()
            value()
        }
    }

    /// The grouped form's switch, on (inert: the picture takes no clicks).
    private var switchOn: some View {
        Toggle("", isOn: .constant(true)).toggleStyle(.switch).labelsHidden().controlSize(.mini)
    }

    private func popUp(_ title: String) -> some View {
        HStack(spacing: 4) {
            Text(title)
            Image(systemName: "chevron.up.chevron.down").font(.caption2)
        }
        .padding(.horizontal, 8).padding(.vertical, 1)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
    }
}

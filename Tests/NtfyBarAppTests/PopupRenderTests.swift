import AppKit
import NtfyBarCore
import PadinaDesignSystem
import SwiftUI
import XCTest
@testable import NtfyBarApp

/// Dev-only review renders of every popup style: `RENDER_STYLES=1 swift test --filter PopupRenderTests`
/// → build/popup-styles/*.png + index.html (gitignored). Offscreen only: the window is never ordered front.
/// Never touches the config or the network: made-up messages, inert buttons, a throwaway config dir.
@MainActor
final class PopupRenderTests: XCTestCase {
    private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private let dir = PopupRenderTests.repo.appendingPathComponent("build/popup-styles")

    override func setUp() {
        setenv("NTFYBAR_CONFIG_DIR", FileManager.default.temporaryDirectory.appendingPathComponent("ntfybar-render-\(UUID().uuidString)").path, 1)
    }

    /// Match the active switch appearance without ordering the window onscreen.
    private final class ActiveWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        @objc(_hasActiveAppearance) var active: Bool { true }
        @objc(hasKeyAppearance) var keyAppearance: Bool { true }
    }

    @discardableResult
    static func png<V: View>(_ view: V, size: CGSize? = nil, name: String, dark: Bool, dir: URL, settle: TimeInterval = 0.05, active: Bool = false) throws -> (NSBitmapImageRep, CGSize) {
        if PDApp.icon == nil {  // the test runner has no app icon: show NtfyBar's
            PDApp.icon = NSImage(contentsOf: repo.appendingPathComponent("Assets/icons/AppIcon.icns"))
        }
        let host = NSHostingView(rootView: view)
        let size = size ?? host.fittingSize
        host.frame = CGRect(origin: .zero, size: size)
        let window = active
            ? ActiveWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            : NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host  // never ordered front: nothing appears on screen
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settle))  // let onAppear/state and transitions settle
        host.layoutSubtreeIfNeeded()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("\(name).png"))
        return (rep, size)
    }

    private func figure(_ name: String, dark: Bool, width: CGFloat, caption: String? = nil) -> String {
        "<figure class=\"\(dark ? "dark" : "light")\"><img src=\"\(name).png\" width=\"\(Int(width))\"><figcaption>\(caption ?? name)</figcaption></figure>"
    }

    // MARK: fixtures beyond the four cases

    private static func worst() -> PopupContent {
        let body = (1...12).map { "Line \($0): **step \($0)** of the nightly job finished in \($0 * 7) s on host build-\($0)." }.joined(separator: "\n") + "\nRunbook: [restart steps](https://example.com/runbook)."
        return PopupFixtures.message(
            "Production deploys · eu-west", title: "Release 4.18.0 rolled out to every region, but two canary checks need a second look before tomorrow",
            body: body, priority: 5, click: "https://example.com/releases/4.18.0",
            actions: [NtfyAction(action: "view", label: "Open release", url: "https://example.com/releases/4.18.0"),
                      NtfyAction(action: "http", label: "Roll back", url: "https://example.com/api/rollback", method: "POST"),
                      NtfyAction(action: "http", label: "Ack", url: "https://example.com/api/ack", method: "POST", clear: true)],
            tags: ["rocket", "prod", "eu-west"],
            attachment: NtfyAttachment(name: "canary-report.pdf", url: "https://example.com/files/canary-report.pdf", size: 482_133),
            markdown: true)
    }

    private static func plugin() throws -> PopupContent {
        let json = #"""
        {"title":"Weekly usage report","icon":"chart.bar.fill","accent":"success",
         "blocks":[{"text":"Usage is **12%** below last week."},{"kv":[["Requests","1.2 M"],["Errors","0.03%"],["p95","182 ms"]]},
                   {"progress":0.62,"label":"Monthly quota: 62%"},{"badge":"On track"}],
         "buttons":[{"id":"open","label":"Open report","style":"prominent"},{"id":"mute","label":"Mute for a week","style":"destructive"}]}
        """#
        return try PopupSpec.parse(JSONValue.parse(json)!).content(key: "plugin", label: "Usage", pluginName: "Reports", topicId: nil, messageId: nil)
    }

    private static func flood() -> PopupContent {
        PopupContent.flood(topicId: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, label: "Builds", count: 7)
    }

    // MARK: renders

    /// The group block with "Dismiss All" in the header and a ✕ on every row, closed and one open, light and dark:
    /// RENDER_DISMISS=<dir>. Offscreen only.
    func testRenderDismissControls() throws {
        guard let out = ProcessInfo.processInfo.environment["RENDER_DISMISS"] else { throw XCTSkip("set RENDER_DISMISS=<dir> to render") }
        let dir = URL(fileURLWithPath: out)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let group = PopupFixtures.group()
        for dark in [false, true] {
            let f = PopupFeed(group.prefix(3).map { PopupState($0) })
            f.toggle(group[1].key)
            try Self.png(PopupView(feed: f, perform: { _, _ in }, relayout: {}), name: "stack-\(dark ? "dark" : "light")", dark: dark, dir: dir)
        }
    }

    /// One message, several, and the hard ones in the layouts a Thread message can land in: RENDER_LONE=<dir>. Offscreen only.
    func testRenderLone() throws {
        guard let out = ProcessInfo.processInfo.environment["RENDER_LONE"] else { throw XCTSkip("set RENDER_LONE=<dir> to render") }
        let dir = URL(fileURLWithPath: out)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let footer = PopupFixtures.message(
            "Greenhouse", title: "Pump restarted", body: "1 restart in: north-pump; tank level 71%\n\nsender: pump-watch@shed-pi\nflow: watering\nevent: 20260102-030405-ab12\nlog: /var/log/pump-watch/events.log",
            priority: 2, tags: ["droplet", "pump-watch@shed-pi"])
        let long = PopupFixtures.message(
            "Greenhouse", title: "The north pump restarted twice in the last hour and the tank level is dropping faster than the usual rate for this time of the year",
            body: "Check the inlet filter.", priority: 3, tags: ["garden"])
        let buttons = PopupFixtures.message(
            "Greenhouse", title: "Camera saw movement", body: "Something moved near the **north door** at 2:53. [Open the log](https://example.com/log)", priority: 3,
            click: "https://example.com/cam", actions: [NtfyAction(action: "view", label: "Open camera", url: "https://example.com/camera"),
                                                        NtfyAction(action: "http", label: "Turn on lights", url: "https://example.com/api/lights", method: "POST")],
            attachment: NtfyAttachment(name: "door-0253.jpg", url: "https://example.com/door-0253.jpg", size: 225_280), markdown: true)
        let bare = PopupFixtures.message("Greenhouse", title: "", body: "Watering done.", priority: 1)
        let scenes: [(String, [PopupContent], AlertStyle)] = [
            ("one", [footer], .thread), ("three", PopupFixtures.thread(), .thread), ("three-same", [long, bare, footer], .thread),
            ("scroll", (0..<9).map { PopupFixtures.thread()[$0 % 3] }, .thread), ("long-title", [long], .thread), ("buttons", [buttons], .thread), ("very-long", [Self.worst()], .thread), ("bare", [bare], .thread),
            ("plugin", [try Self.plugin()], .thread), ("flood", [Self.flood()], .thread),
            ("hairline", [footer], .hairline), ("capsule", [footer], .capsule), ("island", [footer], .island),
        ]
        for dark in [false, true] {
            let look = dark ? "dark" : "light"
            for (name, contents, style) in scenes {
                for open in style.collapsed == nil ? [true] : [false, true] {
                    let feed = PopupFeed(contents.enumerated().map { i, c in var c = c; c.key = "k\(i)"; return PopupState(c, style: style) })
                    try Self.png(PopupView(feed: feed, perform: { _, _ in }, relayout: {}, forceOpen: open), name: "\(name)\(open ? "" : "-closed")-\(look)", dark: dark, dir: dir)
                }
            }
            let named = PopupFixtures.message("Greenhouse sensors and pumps on the north side of the old garden behind the house", title: "Pump stopped", body: "Restart it by hand.", priority: 5)
            let longHigh = PopupFixtures.message("Greenhouse", title: "The north pump restarted twice in the last hour and the tank level is dropping faster than usual", body: "Check the inlet filter.", priority: 4)
            let untitled = PopupFixtures.message("Greenhouse", title: "", body: "Watering failed.", priority: 4)
            for (name, c) in [("capsule-long-topic", named), ("capsule-long-title", longHigh), ("capsule-untitled", untitled), ("capsule-high", PopupFixtures.content(.high))] {
                for open in [false, true] {
                    try Self.png(PopupView(state: PopupState(c, style: .capsule), forceOpen: open), name: "\(name)\(open ? "" : "-closed")-\(look)", dark: dark, dir: dir)
                }
            }
            let rows = PopupFeed([untitled, longHigh, named].enumerated().map { i, c in var c = c; c.key = "r\(i)"; return PopupState(c) } + PopupFixtures.group().prefix(2).map { PopupState($0) })
            rows.auto = []
            try Self.png(PopupView(feed: rows, perform: { _, _ in }, relayout: {}), name: "rows-\(look)", dark: dark, dir: dir)
            rows.toggle("r2")
            try Self.png(PopupView(feed: rows, perform: { _, _ in }, relayout: {}), name: "rows-open-\(look)", dark: dark, dir: dir)
            rows.toggle("r1")
            try Self.png(PopupView(feed: rows, perform: { _, _ in }, relayout: {}), name: "rows-open-title-\(look)", dark: dark, dir: dir)
            rows.alwaysExpanded = true
            try Self.png(PopupView(feed: rows, perform: { _, _ in }, relayout: {}), name: "rows-always-\(look)", dark: dark, dir: dir)
            let mixed = PopupFeed([footer, buttons].enumerated().map { i, c in var c = c; c.key = "t\(i)"; return PopupState(c) }
                + PopupFixtures.group().prefix(2).map { PopupState($0) })
            try Self.png(PopupView(feed: mixed, perform: { _, _ in }, relayout: {}), name: "mixed-\(look)", dark: dark, dir: dir)
        }
    }

    func testRenderAgentCopy() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["RENDER_AGENT_COPY"] else { throw XCTSkip("set RENDER_AGENT_COPY=<dir> to render") }
        let root = URL(fileURLWithPath: out)
        func render(_ dir: URL) throws {
            let demo = PopupFixtures.message(localized("Home"), title: localized("Backup failed"),
                                             body: localized("The nightly backup stopped after 3 of 12 files."), priority: 4)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            func state(_ content: PopupContent, style: AlertStyle? = nil, copied: Bool) -> PopupState {
                let state = PopupState(content, style: style)
                state.snooze = { _ in }
                state.copyForAgent = { false }
                state.agentCopied = copied
                return state
            }
            for dark in [false, true] {
                let appearance = dark ? "dark" : "light"
                for copied in [false, true] {
                    let suffix = copied ? "copied-\(appearance)" : appearance
                    for style in AlertStyle.allCases {
                        let view = PopupView(state: state(demo, style: style, copied: copied), forceOpen: true)
                        try Self.png(view, name: "\(style.rawValue)-\(suffix)", dark: dark, dir: dir)
                        let long = PopupView(state: state(Self.worst(), style: style, copied: copied), forceOpen: true)
                        try Self.png(long, name: "\(style.rawValue)-long-\(suffix)", dark: dark, dir: dir)
                    }
                    let group = PopupFeed(PopupFixtures.group().prefix(3).map { state($0, copied: copied) })
                    group.toggle(group.items[1].content.key)
                    try Self.png(PopupView(feed: group, perform: { _, _ in }, relayout: {}), name: "group-\(suffix)", dark: dark, dir: dir)
                }
                let model = GuideModel(pages: GuideApp.news, labels: nil, isNews: true)
                model.page = try XCTUnwrap(GuideApp.news.firstIndex { $0.id == "copy-for-agent" })
                try Self.png(GuideView(model: model, close: {}).background(Color(nsColor: .windowBackgroundColor)),
                             size: CGSize(width: 560, height: 520), name: "news-copy-for-agent-\(appearance)", dark: dark, dir: dir)
            }
        }
        try render(root)
        if let path = environment["RENDER_AGENT_COPY_ZH"] {
            let bundle = try XCTUnwrap(Bundle(url: URL(fileURLWithPath: path)))
            try withLanguage(bundle) {
                XCTAssertEqual(AgentCopyNotice.label, "拷贝给智能体")
                try render(root.appendingPathComponent("zh-Hans"))
            }
        }
    }

    func testRenderStyles() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RENDER_STYLES"] == "1", "dev-only")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var html: [String] = []
        func popup(_ content: PopupContent, _ style: AlertStyle, open: Bool, attached: Bool = true, contrast: Bool = false,
                   setup: (PopupState) -> Void = { _ in }) -> some View {
            feed([content], style, open: open, attached: attached, contrast: contrast, setup: setup)
        }
        func feed(_ contents: [PopupContent], _ style: AlertStyle, open: Bool, attached: Bool = true, contrast: Bool = false,
                  setup: (PopupState) -> Void = { _ in }) -> some View {
            let feed = PopupFeed(contents.map { PopupState($0, style: style) })
            feed.attached = attached
            feed.items.forEach(setup)
            return PopupView(feed: feed, perform: { _, _ in }, relayout: {}, forceOpen: open, forceContrast: contrast)
        }
        func render(_ view: some View, _ name: String, dark: Bool, caption: String? = nil) throws -> (NSBitmapImageRep, CGSize) {
            let out = try Self.png(view, name: name, dark: dark, dir: dir)
            return out
        }

        // A. The default ladder, each case as it first appears.
        var cells: [String] = []
        for u in PopupUrgency.allCases {
            for dark in [false, true] {
                let name = "ladder-\(u.rawValue)-\(dark ? "dark" : "light")"
                let (_, size) = try render(popup(PopupFixtures.content(u), u.defaultStyle, open: false), name, dark: dark)
                cells.append(figure(name, dark: dark, width: size.width, caption: "\(name) (\(u.defaultStyle.rawValue))"))
            }
        }
        html.append("<h2>A. Default ladder, as each popup first appears</h2><div class=\"row\">\(cells.joined())</div>")

        // B. Every style × case; compact styles closed (c) and open (x). Guard: the closed popup paints nothing outside its shape.
        html.append("<h2>B. Every style × case</h2>")
        for style in AlertStyle.allCases {
            for u in PopupUrgency.allCases {
                cells = []
                for form in style.collapsed == nil ? ["x"] : ["c", "x"] {
                    for dark in [false, true] {
                        let name = "\(style.rawValue)-\(u.rawValue)-\(form)-\(dark ? "dark" : "light")"
                        let (rep, size) = try render(popup(PopupFixtures.content(u), style, open: form == "x"), name, dark: dark)
                        if form == "c", let collapsed = style.collapsed {
                            let probe = style == .island ? CGPoint(x: style.inset + 10, y: collapsed.height + 50)
                                                         : CGPoint(x: size.width / 2, y: collapsed.height + 50)
                            XCTAssertLessThan(probe.y, size.height - style.inset, "\(name): probe outside the card")
                            let alpha = rep.colorAt(x: Int(probe.x * 2), y: Int(probe.y * 2))?.alphaComponent ?? 1
                            XCTAssertEqual(alpha, 0, "\(name): closed popup paints outside its shape, clicks there would not pass through")
                        }
                        cells.append(figure(name, dark: dark, width: size.width))
                    }
                }
                html.append("<h3>\(style.rawValue) · \(u.rawValue)</h3><div class=\"row\">\(cells.joined())</div>")
            }
        }

        // T. Thread: a chatty topic's feed, and a long one that scrolls (pinned to the newest).
        cells = []
        for dark in [false, true] {
            let long = (0..<9).map { i -> PopupContent in
                var c = PopupFixtures.thread()[i % 3]
                c.key = "long-\(i)"
                return c
            }
            for (label, contents) in [("feed", PopupFixtures.thread()), ("scroll", long)] {
                let name = "thread-\(label)-\(dark ? "dark" : "light")"
                let (_, size) = try render(feed(contents, .thread, open: true), name, dark: dark)
                XCTAssertLessThanOrEqual(size.height, AlertStyle.threadMaxHeight + 1, name)
                cells.append(figure(name, dark: dark, width: size.width))
            }
        }
        html.append("<h2>T. Thread</h2><div class=\"row\">\(cells.joined())</div>")

        // C. Hard content, open, in every style.
        html.append("<h2>C. Hard content, open</h2>")
        let hard: [(String, PopupContent, (PopupState) -> Void)] = [
            ("worst", Self.worst(), { _ in }), ("more", Self.worst(), { $0.expanded = true }),
            ("plugin", try Self.plugin(), { _ in }), ("flood", Self.flood(), { _ in }),
            ("feedback", Self.worst(), { $0.flashed = "copy"; $0.failed = "ntfy-0" }),
            ("copied", PopupFixtures.content(.normal), { $0.flashed = "copy" }),
        ]
        for (label, content, setup) in hard {
            cells = []
            for style in AlertStyle.allCases {
                for dark in [false, true] {
                    let name = "\(style.rawValue)-\(label)-\(dark ? "dark" : "light")"
                    let (_, size) = try render(popup(content, style, open: true, setup: setup), name, dark: dark)
                    cells.append(figure(name, dark: dark, width: size.width))
                }
            }
            html.append("<h3>\(label)</h3><div class=\"row\">\(cells.joined())</div>")
        }

        // D. An Island that is not first in its column: rounded top, detached.
        cells = []
        for form in ["c", "x"] {
            for dark in [false, true] {
                let name = "island-detached-\(form)-\(dark ? "dark" : "light")"
                let (_, size) = try render(popup(PopupFixtures.content(.low), .island, open: form == "x", attached: false), name, dark: dark)
                cells.append(figure(name, dark: dark, width: size.width))
            }
        }
        html.append("<h2>D. Detached Island</h2><div class=\"row\">\(cells.joined())</div>")

        // E. The group block: several pop-ups at once in one card (rows newest first, ≤ 5 + "+N more").
        cells = []
        let group = PopupFixtures.group()
        let blocks: [(String, [PopupContent], (PopupFeed) -> Void)] = [
            ("2", Array(group.prefix(2)), { _ in }),
            ("4-one-open", Array(group.prefix(4)), { $0.toggle(group[1].key) }),
            ("7", group, { _ in }),
            ("7-always", group, { $0.alwaysExpanded = true; $0.maxHeight = 820 }),
            ("with-thread", PopupFixtures.thread() + Array(group.prefix(2)), { _ in }),
        ]
        for (label, contents, setup) in blocks {
            for dark in [false, true] {
                let f = PopupFeed(contents.map { PopupState($0) })
                setup(f)
                XCTAssertEqual(f.mode, .block, label)
                let name = "block-\(label)-\(dark ? "dark" : "light")"
                let (_, size) = try render(PopupView(feed: f, perform: { _, _ in }, relayout: {}), name, dark: dark)
                cells.append(figure(name, dark: dark, width: size.width))
            }
        }
        for dark in [false, true] {
            let f = PopupFeed(group.prefix(3).map { PopupState($0) })
            let name = "block-hc-\(dark ? "dark" : "light")"
            let (_, size) = try render(PopupView(feed: f, perform: { _, _ in }, relayout: {}, forceContrast: true), name, dark: dark)
            cells.append(figure(name, dark: dark, width: size.width))
        }
        html.append("<h2>E. Group block: 2, 4 with one open, 7 (+2 more), 7 always expanded, rows + Thread, Increase Contrast</h2><div class=\"row\">\(cells.joined())</div>")

        // F. The Increase Contrast look.
        cells = []
        for style in AlertStyle.allCases {
            for dark in [false, true] {
                let name = "hc-\(style.rawValue)-\(dark ? "dark" : "light")"
                let contents = style == .thread ? PopupFixtures.thread() : [PopupFixtures.content(.urgent)]
                let (_, size) = try render(feed(contents, style, open: true, contrast: true), name, dark: dark)
                cells.append(figure(name, dark: dark, width: size.width))
            }
        }
        html.append("<h2>F. Increase Contrast</h2><div class=\"row\">\(cells.joined())</div>")

        // G. Settings › General › Popup style.
        cells = []
        for dark in [false, true] {
            let name = "settings-popup-style-\(dark ? "dark" : "light")"
            let view = PopupStyleSection(styles: .constant([:])).padding(20).environment(\.pdTheme, Theme.look)
                .frame(width: 560, height: 370).background(Color(nsColor: .windowBackgroundColor))
            try Self.png(view, size: CGSize(width: 560, height: 370), name: name, dark: dark, dir: dir)
            cells.append(figure(name, dark: dark, width: 560))
        }
        for dark in [false, true] {  // the Guide picture alone, on an opaque stage: is any softness the picture's own?
            let name = "guide-picture-style-cases-\(dark ? "dark" : "light")"
            try Self.png(GuidePicture(art: .styleCases).frame(width: 512, height: 250).background(Color(nsColor: .windowBackgroundColor)),
                         size: CGSize(width: 512, height: 250), name: name, dark: dark, dir: dir)
            cells.append(figure(name, dark: dark, width: 512))
        }
        html.append("<h2>G. Settings › General › Popup style</h2><div class=\"row\">\(cells.joined())</div>")

        let guide = try guidePages()
        html.insert(contentsOf: ["<h2>What's New and Guide: new and changed pages (NEXT)</h2>"] + guide.changed, at: 0)
        html += ["<h2>H. Every other Guide page</h2>"] + guide.rest
        try page(title: "NtfyBar popup styles", intro: """
            Default ladder: low → Island, default → Capsule, high and urgent → Hairline. c = as it first appears (closed),
            x = open (on hover or click). Animations are not captured.
            Guide pages are real GuideView renders at the window's size.
            """, body: html).write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }

    /// H. Every Guide and What's New page, light and dark → tour-<id>[-dark].png, news-<id>[-dark].png.
    /// Returns the HTML: new and changed pages, then every other page.
    private func guidePages() throws -> (changed: [String], rest: [String]) {
        var sections: [(changed: Bool, html: String)] = []
        func pages(_ list: [GuidePage], _ prefix: String, labels: [GuidePageLabel]? = nil) throws {
            for i in list.indices {
                var cells: [String] = []
                for dark in [false, true] {
                    let model = GuideModel(pages: list, labels: labels, isNews: prefix == "news")
                    model.page = i
                    let name = "\(prefix)-\(list[i].id)\(dark ? "-dark" : "")"
                    try Self.png(GuideView(model: model, close: {}).background(Color(nsColor: .windowBackgroundColor)),
                                 size: CGSize(width: 560, height: 520), name: name, dark: dark, dir: dir, settle: 0.6)
                    cells.append(figure(name, dark: dark, width: 560))
                }
                let changed = list[i].introduced == "NEXT" || list[i].updated == "NEXT"
                sections.append((changed, "<h3>\(prefix) · \(list[i].id)\(changed ? " (NEXT)" : "")</h3><div class=\"row\">\(cells.joined())</div>"))
            }
        }
        try pages(GuideApp.news, "news", labels: GuideApp.news.map { GuidePageLabel(badge: GuideSchedule.badge($0, seen: "0").text) })
        try pages(GuideApp.tour, "tour")
        return (sections.filter(\.changed).map(\.html), sections.filter { !$0.changed }.map(\.html))
    }

    func page(title: String, intro: String, body: [String]) -> String {
        """
        <!doctype html><meta charset="utf-8"><title>\(title)</title>
        <style>body{font:13px -apple-system,sans-serif;margin:24px;background:#f4f4f6}h2{margin:36px 0 8px}h3{margin:20px 0 8px}
        .row{display:flex;flex-wrap:wrap;gap:16px;align-items:flex-start}figure{margin:0;padding:16px;border-radius:10px}
        .light{background:#dfe4ec}.dark{background:#1c1f26;color:#ccc}figcaption{margin-top:6px;font:11px ui-monospace,monospace}</style>
        <h1>\(title)</h1><p>\(intro)</p>
        \(body.joined(separator: "\n"))
        """
    }
}

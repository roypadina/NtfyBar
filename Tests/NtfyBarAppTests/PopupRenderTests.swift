import AppKit
import NtfyBarCore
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

    @discardableResult
    static func png<V: View>(_ view: V, size: CGSize? = nil, name: String, dark: Bool, dir: URL, settle: TimeInterval = 0.05) throws -> (NSBitmapImageRep, CGSize) {
        let host = NSHostingView(rootView: view)
        let size = size ?? host.fittingSize
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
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

    func testRenderStyles() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RENDER_STYLES"] == "1", "dev-only")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var html: [String] = []
        func popup(_ content: PopupContent, _ style: AlertStyle, open: Bool, attached: Bool = true, opaque: Bool = false,
                   theme: PopupTheme = .nativeGlass, setup: (PopupState) -> Void = { _ in }) -> some View {
            feed([content], style, open: open, attached: attached, opaque: opaque, theme: theme, setup: setup)
        }
        func feed(_ contents: [PopupContent], _ style: AlertStyle, open: Bool, attached: Bool = true, opaque: Bool = false,
                  theme: PopupTheme = .nativeGlass, setup: (PopupState) -> Void = { _ in }) -> some View {
            let feed = PopupFeed(contents.map { PopupState($0, style: style) })
            feed.attached = attached
            feed.items.forEach(setup)
            return PopupView(feed: feed, perform: { _, _ in }, relayout: {}, forceOpen: open, forceOpaque: opaque)
                .environment(\.popupTheme, theme)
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
        html.append("<h2>B. Every style × case × theme</h2>")
        for theme in PopupTheme.all {
        for style in AlertStyle.allCases {
            for u in PopupUrgency.allCases {
                cells = []
                for form in style.collapsed == nil ? ["x"] : ["c", "x"] {
                    for dark in [false, true] {
                        let name = "\(theme.id == "nativeGlass" ? "" : theme.id + "-")\(style.rawValue)-\(u.rawValue)-\(form)-\(dark ? "dark" : "light")"
                        let (rep, size) = try render(popup(PopupFixtures.content(u), style, open: form == "x", theme: theme), name, dark: dark)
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
                html.append("<h3>\(theme.name) · \(style.rawValue) · \(u.rawValue)</h3><div class=\"row\">\(cells.joined())</div>")
            }
        }
        }

        // T. Thread: a chatty topic's feed, and a long one that scrolls (pinned to the newest).
        cells = []
        for theme in PopupTheme.all {
            for dark in [false, true] {
                let long = (0..<9).map { i -> PopupContent in
                    var c = PopupFixtures.thread()[i % 3]
                    c.key = "long-\(i)"
                    return c
                }
                for (label, contents) in [("feed", PopupFixtures.thread()), ("scroll", long)] {
                    let name = "\(theme.id == "nativeGlass" ? "" : theme.id + "-")thread-\(label)-\(dark ? "dark" : "light")"
                    let (_, size) = try render(feed(contents, .thread, open: true, theme: theme), name, dark: dark)
                    XCTAssertLessThanOrEqual(size.height, AlertStyle.threadMaxHeight + 1, name)
                    cells.append(figure(name, dark: dark, width: size.width))
                }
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

        // E. A stack placed by the real layout: Island (first, attached), Capsule, Hairline, a second Island (detached).
        cells = []
        let compact: [([PopupContent], AlertStyle)] = [([PopupFixtures.content(.low)], .island), ([PopupFixtures.content(.normal)], .capsule),
                                                      ([PopupFixtures.content(.urgent)], .hairline), ([PopupFixtures.content(.low)], .island)]
        let ladder: [([PopupContent], AlertStyle)] = [([PopupFixtures.content(.urgent)], .hairline), ([PopupFixtures.content(.high)], .hairline),
                                                     (PopupFixtures.thread(), .thread)]
        for (stackName, stack) in [("ladder", ladder), ("compact", compact)] {
        for position in PopupSettings.Position.allCases {
            for dark in [false, true] {
                let states = stack.map { cs, s -> PopupFeed in
                    let st = PopupFeed(cs.map { c in
                        var c = c
                        c.position = position
                        return PopupState(c, style: s)
                    })
                    st.cardHeight = NSHostingView(rootView: PopupView(feed: st, perform: { _, _ in }, relayout: {})).fittingSize.height - s.inset
                    return st
                }
                let canvas = CGRect(x: 0, y: 0, width: 1100, height: 900)
                let items = states.map { PopupPanel.StackItem(position: $0.lead.content.position, style: $0.style, visualHeight: $0.visualHeight,
                                                              cardHeight: $0.cardHeight) }
                let layout = PopupPanel.stackFrames(items, visible: canvas, menuBarBottom: canvas.maxY)
                for (st, l) in zip(states, layout) { st.attached = l.attached }
                let view = ZStack(alignment: .topLeading) {
                    Rectangle().fill(dark ? Color(white: 0.18) : Color(white: 0.86))
                    Rectangle().fill(Color.black.opacity(0.85)).frame(height: 24)  // the menu bar
                    ForEach(Array(zip(states, layout).enumerated()), id: \.offset) { _, pair in
                        PopupView(feed: pair.0, perform: { _, _ in }, relayout: {})
                            .frame(width: pair.1.frame.width, height: pair.1.frame.height)
                            .offset(x: pair.1.frame.minX, y: canvas.maxY - pair.1.frame.maxY + 24)
                    }
                }
                .frame(width: canvas.width, height: canvas.height + 24, alignment: .topLeading)
                let name = "stack-\(stackName)-\(position == .topCenter ? "center" : "right")-\(dark ? "dark" : "light")"
                try Self.png(view, size: CGSize(width: canvas.width, height: canvas.height + 24), name: name, dark: dark, dir: dir)
                cells.append(figure(name, dark: dark, width: canvas.width))
            }
        }
        }
        html.append("<h2>E. Stacks: the default (urgent and high Hairlines above the Thread), then Island, Capsule, Hairline, Island</h2><div class=\"row\">\(cells.joined())</div>")

        // F. The Increase Contrast / Reduce Transparency look.
        cells = []
        for theme in PopupTheme.all {
        for style in AlertStyle.allCases {
            for dark in [false, true] {
                let name = "\(theme.id == "nativeGlass" ? "" : theme.id + "-")hc-\(style.rawValue)-\(dark ? "dark" : "light")"
                let contents = style == .thread ? PopupFixtures.thread() : [PopupFixtures.content(.urgent)]
                let (_, size) = try render(feed(contents, style, open: true, opaque: true, theme: theme), name, dark: dark)
                cells.append(figure(name, dark: dark, width: size.width))
            }
        }
        }
        html.append("<h2>F. Increase Contrast (opaque)</h2><div class=\"row\">\(cells.joined())</div>")

        // G. Settings › General › Popup style.
        cells = []
        for dark in [false, true] {
            let name = "settings-popup-style-\(dark ? "dark" : "light")"
            let view = Form { PopupStyleSection(styles: .constant([:])) }.formStyle(.grouped)
                .frame(width: 560, height: 330).background(Color(nsColor: .windowBackgroundColor))
            try Self.png(view, size: CGSize(width: 560, height: 330), name: name, dark: dark, dir: dir)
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
            x = open (on hover or click). Material renders flat offscreen; animations are not captured.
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

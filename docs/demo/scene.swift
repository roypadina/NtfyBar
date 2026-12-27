// NtfyBar demo: the real PopupView (scenes 2 and 3) and the real bell panel, RecentPanelView (scene 4), fed by the real engine and history with fake data.
// The app's sources are compiled unchanged as a module (render.sh); only Updates.swift (Sparkle) is stubbed (stubs.swift).
// The bell is the app's own template glyph (Assets/icons/menubar@2x.png) plus the unread count, as the app's status item draws them.
import AppKit
@testable import NtfyBarApp
import NtfyBarCore
import PadinaDesignSystem
import SwiftUI

private let cal = Calendar(identifier: .gregorian)
private func at(_ h: Int, _ m: Int) -> Date {  // today: the panel heads the messages "Today"
    cal.date(bySettingHour: h, minute: m, second: 12, of: Date())!
}

// MARK: - fake data (public-clean: ntfy.sh, made-up topics, example.com)

private let server = UUID(uuidString: "00000000-0000-4000-8000-0000000000A1")!
private let backupsId = UUID(uuidString: "00000000-0000-4000-8000-0000000000B1")!
private let buildsId = UUID(uuidString: "00000000-0000-4000-8000-0000000000B2")!
private let homeId = UUID(uuidString: "00000000-0000-4000-8000-0000000000B3")!

private let backups: TopicConfig = {
    var t = TopicConfig(id: backupsId, serverId: server, topic: "ntfybar-7b3e95f0c1", label: "Backups")
    t.alerts["5"] = AlertBand(show: .both, timeoutSec: 0, sound: nil)  // "Close the popup after: Stays" for urgent messages (Config.swift AlertBand)
    return t
}()
private let builds = TopicConfig(id: buildsId, serverId: server, topic: "ci-builds", label: "CI builds")
private let home = TopicConfig(id: homeId, serverId: server, topic: "home-server", label: "Home server")
private let config: Config = { var c = Config(); c.servers = [ServerConfig(id: server, url: "https://ntfy.sh")]; c.topics = [backups, builds, home]; return c }()

private func message(_ topic: TopicConfig, _ id: String, _ title: String, body: String = "", priority: Int = 3, click: String? = nil, minute: Int) -> Message {
    let n = NtfyMessage(id: id, time: Int64(at(9, minute).timeIntervalSince1970), topic: topic.topic, title: title, message: body, priority: priority, click: click)
    return Message(topicId: topic.id, ntfy: n, receivedAt: at(9, minute), isCatchUp: false, read: true, raw: "")
}

// What the curl in the Terminal window sends (README "Usage": curl -H "Title: …" -d "…" ntfy.sh/<topic>).
private let arrived = message(backups, "msg-5", "Backup failed on nas", body: "Disk almost full: 4 GB free. Nightly job skipped.", priority: 5,
                              click: "https://nas.example.com/backups", minute: 41)
private let history: [Message] = [  // newest first
    arrived,
    message(builds, "msg-4", "Build 482 passed", body: "All 318 tests passed in 6 min.", minute: 37),
    message(home, "msg-3", "Nightly update finished", body: "4 packages updated.", minute: 12),
    message(backups, "msg-2", "Backup done", body: "3.1 GB, no errors", minute: 2),
]

// MARK: - the bell's panel: the app's RecentPanelView over a throwaway config and history, the engine never started

private let panelRadius: CGFloat = 14

/// Never on screen, drawn as the front window (as Renderer.swift does).
private final class OffscreenWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
    override var backingScaleFactor: CGFloat { 2 }
    @objc func _hasActiveAppearance() -> Bool { true }
    @objc func hasKeyAppearance() -> Bool { true }
}

@MainActor private func snapshotView(_ view: some View, size: CGSize) -> CGImage {
    let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark).environment(\.controlActiveState, .key))
    host.frame.size = size
    let window = OffscreenWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.8))  // onAppear, header and bar measuring
    host.layoutSubtreeIfNeeded()
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * Demo.scale), pixelsHigh: Int(size.height * Demo.scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep.cgImage!
}

/// The panel closed and with the newest message opened in place (`RecentList.toggle`, what a click on its row does).
@MainActor private func panelImages(height: CGFloat) -> (closed: CGImage, open: CGImage) {
    let store = ConfigStore(directory: URL(fileURLWithPath: ProcessInfo.processInfo.environment["NTFYBAR_CONFIG_DIR"]!))
    try! store.ensureDirectory()
    try! store.saveConfig(config)
    let db = try! HistoryStore(url: store.historyURL)
    for m in history { db.insert(Message(topicId: m.topicId, ntfy: m.ntfy, receivedAt: m.receivedAt, isCatchUp: false, read: true,
                                         raw: String(decoding: try! JSONEncoder().encode(m.ntfy), as: UTF8.self))) }
    let model = AppModel(engine: try! Engine(store: store))
    let list = RecentList(model: model, defaults: UserDefaults(suiteName: "ntfybar-demo")!)
    func shot() -> CGImage {
        snapshotView(RecentPanelView(list: list, height: height, connection: .init("Connected · 3 topics")),
                     size: CGSize(width: RecentPanelView.size.width, height: height))
    }
    let closed = shot()
    list.toggle(list.messages[0])
    return (closed, shot())
}

// MARK: - status item: StatusItem.render (template glyph, then the unread count when > 0)

private func glyphSlot(_ width: CGFloat) -> String {  // reserves the glyph's width in the kit's status item; the glyph is drawn over it
    var s = ""
    while (s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width < width { s += " " }
    return s
}

private let glyph: CGImage = {  // Assets/icons/menubar@2x.png, tinted like a menu bar template image
    let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NTFYBAR_ASSETS"]! + "/menubar@2x.png")
    let img = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil)!
    let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let r = CGRect(x: 0, y: 0, width: img.width, height: img.height)
    ctx.draw(img, in: r); ctx.setBlendMode(.sourceIn); ctx.setFillColor(CGColor(gray: 1, alpha: 0.95)); ctx.fill(r)
    return ctx.makeImage()!
}()
private let glyphSize: CGFloat = 18  // menubar.png is 18x18 pt

@MainActor private func drawBar(_ c: Canvas, unread: Int, active: Bool = false) -> CGRect {
    let count = unread > 0 ? "\(unread)" : ""  // NtfyBarApp.swift:51 (99+ above 99)
    let f = c.menuBar(app: StatusItem(text: glyphSlot(glyphSize + (unread > 0 ? 3 : 0)) + count), appActive: active, appName: "Terminal", menus: ["Shell", "Edit", "View", "Window", "Help"])  // 3 pt gap as the other apps' HStack labels
    c.draw(glyph, in: CGRect(x: f.minX + 8, y: (Demo.barHeight - glyphSize) / 2, width: glyphSize, height: glyphSize))
    return f
}

// MARK: - the Terminal window (the only element that is not the app: the README's curl pattern in zsh)

private struct TerminalView: View {
    let ran: Bool
    private static let lines = [
        "~ % curl -H \"Title: Backup failed on nas\" \\",
        "> -H \"Priority: urgent\" \\",
        "> -H \"Click: https://nas.example.com/backups\" \\",
        "> -d \"Disk almost full: 4 GB free. Nightly job skipped.\" \\",
        "> ntfy.sh/ntfybar-7b3e95f0c1 > /dev/null",
    ]
    private func line(_ s: String) -> some View { Text(s).font(.system(size: 12, design: .monospaced)).foregroundStyle(.white.opacity(0.92)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(Self.lines.enumerated()), id: \.offset) { i, s in
                if !ran && i == Self.lines.count - 1 { HStack(spacing: 0) { line(s); caret } } else { line(s) }
            }
            if ran { HStack(spacing: 0) { line("~ % "); caret } }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(white: 0.10))
    }
    private var caret: some View { Rectangle().fill(.white.opacity(0.75)).frame(width: 7, height: 14) }
}

// MARK: - geometry helpers

private let W = Demo.size.width, H = Demo.size.height
@MainActor private var popupOrigin: CGPoint { CGPoint(x: W / 2 - AlertStyle.width / 2, y: Demo.barHeight + 12) }  // PopupPanel.frame: top centre, 12 pt margin under the bar
private let terminalSize = CGSize(width: 470, height: 128)
private let terminalOrigin = CGPoint(x: W * 0.07, y: H * 0.56)

@MainActor private func popupImage(flashed: String? = nil) -> CGImage {
    let state = PopupState(PopupContent.forMessage(PopupRequest(message: arrived, label: "Backups", settings: backups.popup.settings(timeoutSec: backups.band(5).timeoutSec))))
    state.flashed = flashed
    return renderView(PopupView(state: state))!  // priority 5: the urgent Hairline card
}

/// Rect (canvas points, relative to the popup image) of the first prominent (accent-filled) button: the Open button. The row is Open, Copy, <spacer>, Dismiss.
private func prominentButton(_ img: CGImage) -> CGRect {
    let w = img.width, h = img.height
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    var minX = w, maxX = -1, minY = h, maxY = -1
    for y in h / 2..<h { for x in 0..<w where x > w / 20 {  // button row = lower half (the header's "Urgent" pill shares the red)
        let i = (y * w + x) * 4
        // Theme.critical dark = (1.00, 0.35, 0.31)
        if px[i + 3] > 250, px[i] > 235, px[i + 1] > 70, px[i + 1] < 110, px[i + 2] > 60, px[i + 2] < 100 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
    } }
    precondition(maxX >= 0, "no prominent button found in the rendered popup")
    return CGRect(x: CGFloat(minX) / Demo.scale, y: CGFloat(minY) / Demo.scale, width: CGFloat(maxX - minX + 1) / Demo.scale, height: CGFloat(maxY - minY + 1) / Demo.scale)
}

@MainActor func ntfyBarScenes() -> [Scene] {
    let popup = popupImage(), popupCopied = popupImage(flashed: "copy")
    let terminalTyped = captureWindow(TerminalView(ran: false), size: terminalSize, title: "demo — -zsh — 58×6")!
    let terminalRan = captureWindow(TerminalView(ran: true), size: terminalSize, title: "demo — -zsh — 58×6")!

    // Hairline's button row: Open (prominent, found by colour) first, Copy 6 pt after it, Dismiss right-aligned (card padding 16).
    let open = prominentButton(popup).offsetBy(dx: popupOrigin.x, dy: popupOrigin.y)
    func buttonWidth(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width) + 22 }  // quiet button: 12 semibold, padding 11
    let copyCenter = CGPoint(x: open.maxX + PDSpace.gap + buttonWidth("Copy") / 2, y: open.midY)
    let dismissCenter = CGPoint(x: popupOrigin.x + CGFloat(popup.width) / Demo.scale - 16 - buttonWidth("Dismiss") / 2, y: open.midY)

    let item = Canvas(background: nil).menuBar(app: StatusItem(text: glyphSlot(glyphSize)), appName: "Terminal", menus: ["Shell", "Edit", "View", "Window", "Help"])
    // The popover: under the bell, kept on screen as NSPopover does.
    let panelHeight: CGFloat = 475  // ends above the caption pill
    let panels = panelImages(height: panelHeight)
    let panelOrigin = CGPoint(x: min(item.midX - RecentPanelView.size.width / 2, W - RecentPanelView.size.width - 8), y: Demo.barHeight + 10)
    let firstCard = CGPoint(x: panelOrigin.x + 160, y: panelOrigin.y + 262)  // the newest message's title, seen in the rendered panel

    func desktop(_ c: Canvas, ran: Bool) {
        c.window(ran ? terminalRan : terminalTyped, at: terminalOrigin, radius: 16)
    }
    func slide(_ c: Canvas, _ image: CGImage, t: Double, appear: Double) {  // PopupPanel.show: 0.28 s ease-out, 14 pt rise
        let s = easeOut(ramp(t, appear, appear + 0.28))
        if s > 0 { c.panel(image, at: CGPoint(x: popupOrigin.x, y: popupOrigin.y - 14 * (1 - s)), radius: PDRadius.notice, alpha: CGFloat(s)) }
    }

    // 1. the script: one curl, Return at 1.5 s
    let s1 = Scene(name: "script", duration: 2.4, caption: "One curl from any script sends a message") { t in
        let c = Canvas()
        _ = drawBar(c, unread: 0)
        desktop(c, ran: t >= 1.5)
        return c.image
    }

    // 2. the popup arrives (EffectPerformer.showPopup): the unread count appears with it (Engine.refreshCounters runs before the effects)
    let s2 = Scene(name: "popup", duration: 3.0, caption: "The popup stays on screen until you act") { t in
        let c = Canvas()
        _ = drawBar(c, unread: t >= 0.3 ? 1 : 0)
        desktop(c, ran: true)
        slide(c, popup, t: t, appear: 0.3)
        return c.image
    }

    // 3. Copy flashes "Copied ✓" (1.5 s, popup stays, still unread); Dismiss = markRead + 0.15 s fade -> the count disappears at once
    let path3 = CursorPath(start: CGPoint(x: W * 0.84, y: H * 0.42),
                           moves: [.init(t0: 0.10, t1: 0.75, to: copyCenter),
                                   .init(t0: 1.55, t1: 2.10, to: dismissCenter)],
                           clicks: [0.95, 2.30])
    let s3 = Scene(name: "act", duration: 3.0, caption: "Copy or dismiss. Dismissed counts as read") { t in
        let c = Canvas()
        let dismissed = t >= 2.30
        _ = drawBar(c, unread: dismissed ? 0 : 1)
        desktop(c, ran: true)
        let gone = ramp(t, 2.30, 2.45)
        if gone < 1 { c.panel(t >= 0.95 && t < 2.45 ? popupCopied : popup, at: popupOrigin, radius: PDRadius.notice, alpha: CGFloat(1 - gone)) }
        let click = path3.click(t)
        c.cursor(at: path3.position(t), alpha: CGFloat(ramp(t, 0.0, 0.25) * (1 - ramp(t, 2.55, 2.80))), press: click.press, pulse: click.pulse)
        return c.image
    }

    // 4. the panel: a click on the bell opens it; a click on the newest card opens the message in place; a click on the desktop closes it
    let path4 = CursorPath(start: CGPoint(x: W * 0.42, y: H * 0.46),
                           moves: [.init(t0: 0.10, t1: 0.70, to: CGPoint(x: item.midX, y: Demo.barHeight / 2)),
                                   .init(t0: 1.20, t1: 1.90, to: firstCard),
                                   .init(t0: 3.00, t1: 3.50, to: CGPoint(x: W * 0.36, y: H * 0.50))],
                           clicks: [0.80, 2.10, 3.70])
    let s4 = Scene(name: "panel", duration: 4.2, caption: "Recent messages stay one click away") { t in
        let c = Canvas()
        let fadeIn = ramp(t, 0.80, 0.92), fadeOut = 1 - ramp(t, 3.70, 3.82)
        let open = t >= 0.80 && fadeOut > 0
        _ = drawBar(c, unread: 0, active: open)
        desktop(c, ran: true)
        if open {
            let alpha = CGFloat(min(fadeIn, fadeOut)), expanded = CGFloat(ramp(t, 2.10, 2.25))
            c.panel(panels.closed, at: panelOrigin, radius: panelRadius, alpha: alpha)
            if expanded > 0 { c.panel(panels.open, at: panelOrigin, radius: panelRadius, alpha: expanded * alpha) }
        }
        let click = path4.click(t)
        c.cursor(at: path4.position(t), alpha: CGFloat(ramp(t, 0.0, 0.25) * (1 - ramp(t, 3.85, 4.05))), press: click.press, pulse: click.pulse)
        return c.image
    }
    return [s1, s2, s3, s4]
}

@main struct NtfyBarDemo {
    @MainActor static func main() {
        PDApp.icon = NSImage(contentsOfFile: ProcessInfo.processInfo.environment["NTFYBAR_ASSETS"]! + "/AppIcon.icns")  // the demo has no bundle icon
        Demo.run(scenes: ntfyBarScenes())
    }
}

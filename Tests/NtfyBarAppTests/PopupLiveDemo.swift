import AppKit
import NtfyBarCore
import XCTest
@testable import NtfyBarApp

/// Dev-only LIVE check of the real popups on screen: `LIVE_DEMO=1`, run the test bundle directly, kill it to stop.
/// No engine, no config, no Sparkle, no network: made-up messages fed straight to `PopupPanel`, attachment links
/// removed, and buttons that never open, copy or send (Open and Dismiss close, the rest flash Done ✓).
@MainActor
final class PopupLiveDemo: XCTestCase {
    func testLive() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE_DEMO"] == "1", "dev-only, shows windows")
        NSApplication.shared.setActivationPolicy(.accessory)
        var n = 0
        func live(_ c: PopupContent, timeout: Int = 60) -> PopupContent {
            var c = c
            n += 1
            c.key = "live-\(n)"
            c.date = Date()
            c.timeoutSec = timeout
            if let a = c.attachment { c.attachment = (a.label, nil) }  // no link to follow
            return c
        }
        func show(_ c: PopupContent) {
            let style = c.urgency.defaultStyle
            print("\(Date()) show \(c.key) \(c.urgency.rawValue) → \(style.rawValue): \(c.header) / \(c.title)")
            fflush(stdout)
            PopupPanel.show(c, style: style) { button, state in
                print("\(Date()) tap \(state.content.key) \(button.id)")
                fflush(stdout)
                switch button.action {
                case .dismiss, .open: PopupPanel.dismiss(state)
                default:
                    state.flashed = button.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if state.flashed == button.id { state.flashed = nil } }
                }
            }
        }
        let steps: [(TimeInterval, () -> Void)] = [
            (0, {  // 1. a burst of three, two topics, into the Thread
                PopupFixtures.thread().forEach { show(live($0)) }
            }),
            (20, {  // 2. two more into the Thread
                show(live(PopupFixtures.message("nas-backup", title: "Snapshot replicated", body: "Snapshot **Photos-0253** copied to the offsite NAS.",
                                                priority: 3, markdown: true, topic: 3)))
                show(live(PopupFixtures.message("home", title: "Front door closed", body: "The courier left; the door is locked.", priority: 2, topic: 4)))
            }),
            (40, { show(live(PopupFixtures.content(.high))) }),          // 3. high, alone (Hairline)
            (60, { show(live(PopupFixtures.content(.urgent), timeout: 0)) }),  // 4. urgent, alone, stays
            (80, {  // 5. a single min message (joins the Thread)
                show(live(PopupFixtures.message("weather", title: "Light rain after 18:00", body: "Bring the cushions in.", priority: 1, topic: 5)))
            }),
        ]
        for (at, step) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + at, execute: step) }
        print("\(Date()) live demo running; kill this process to stop")
        fflush(stdout)
        NSApp.run()  // never returns: stop by killing the process
    }
}

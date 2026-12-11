import AppKit
import SwiftUI
import XCTest
@testable import NtfyBarApp

/// Dev-only review renders of the feedback card and form: `RENDER_FEEDBACK=1 swift test --filter FeedbackRenderTests`
/// → build/feedback/*.png (gitignored). Offscreen only.
@MainActor
final class FeedbackRenderTests: XCTestCase {
    private static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testRenderFeedback() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RENDER_FEEDBACK"] == "1", "dev-only")
        _ = NSApplication.shared  // the card reads NSApp.applicationIconImage
        let dir = Self.repo.appendingPathComponent("build/feedback")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let app = FeedbackApp(name: "NtfyBar", slug: "ntfybar", repo: "roypadina/NtfyBar", compiledEndpoint: "http://127.0.0.1:8787",
                              diagnostics: { ["macOS notifications: allowed", "Topics: 3 (3 on)", "Paused: no"] },
                              supporterNote: "Tipped on Ko-fi? Add your Ko-fi name and your request goes to the front of my queue.")
        let background = Color(nsColor: .windowBackgroundColor)
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let card = FeedbackCardView(appName: "NtfyBar", accent: Theme.info, onAccent: Theme.onSignal)
            try PopupRenderTests.png(card.background(background), size: CGSize(width: 396, height: 250), name: "card-\(mode)", dark: dark, dir: dir)
            for kind in FeedbackKind.allCases {
                let model = FeedbackFormModel(app: app, kind: kind)
                if kind == .bug { model.title = "Popup didn't show for a high-priority message"; model.details = "The popup never appeared." }
                try PopupRenderTests.png(FeedbackForm(model: model).background(background), size: CGSize(width: 500, height: 500),
                                         name: "form-\(kind.rawValue)-\(mode)", dark: dark, dir: dir)
            }
            let sent = FeedbackFormModel(app: app, kind: .bug)
            sent.phase = .sent(42, URL(string: "https://github.com/roypadina/NtfyBar/issues/42")!)
            try PopupRenderTests.png(FeedbackForm(model: sent).background(background), size: CGSize(width: 500, height: 220), name: "form-sent-\(mode)", dark: dark, dir: dir)
        }
    }
}

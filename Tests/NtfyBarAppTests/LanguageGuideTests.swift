import NtfyBarCore
import XCTest
@testable import NtfyBarApp

@MainActor
final class LanguageGuideTests: XCTestCase {
    func testGuidePageLinksAndVersionStampsStayStable() throws {
        let defaultsName = "language-guide-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let store = GuideStore(defaults)
        let translations = ["A title with 94%": "标题", "A **body**": "正文", "A picture": "图片",
                            "A change": "变更", "New in %@": "新增于 %@", "Updated in %@": "更新于 %@",
                            "news-id": "新闻标识", "tour-id": "导览标识", "1.2.0": "版本"]
        try withLanguage(translations) {
            let page = GuidePage(news: "news-id", introduced: "1.1.0", updated: "1.2.0", changed: "A change",
                                 title: "A title with 94%", text: "A **body**", picture: "A picture", art: .history, guide: "tour-id")
            XCTAssertEqual(page.id, "news-id")
            XCTAssertEqual(page.guide, "tour-id")
            XCTAssertEqual(page.introduced, "1.1.0")
            XCTAssertEqual(page.stamp, "1.2.0")
            XCTAssertEqual(GuideSchedule.pending([page], seen: "1.1.0", current: "1.2.0").map(\.id), ["news-id"])
            let badge = GuideSchedule.badge(page, seen: "1.1.0")
            XCTAssertEqual(badge.version, "1.2.0")
            GuideSchedule.closedNews(store, from: "1.1.0", current: badge.version)
            XCTAssertEqual(store.newsFrom, "1.1.0")
            XCTAssertEqual(store.newsSeenVersion, "1.2.0")
        }
    }

    func testMenuBarTime() {
        XCTAssertEqual(GuidePicture.menuBarTime(language: "en"), "Mon 9:41")
        XCTAssertNotEqual(GuidePicture.menuBarTime(language: "zh-Hans"), "Mon 9:41")
    }

    func testFeedbackPreviewTranslatesTheSameFactsWithoutChangingGitHubFields() throws {
        let diagnostics = { (preview: Bool) in
            FeedbackDiagnostics.lines(authorization: .authorized, topics: 12345, enabled: 2, paused: false, preview: preview)
        }
        let app = FeedbackApp(name: "Example", slug: "example", repo: "example/project", diagnostics: { diagnostics(false) },
                              previewDiagnostics: { diagnostics(true) })
        let model = FeedbackFormModel(app: app, kind: .bug)
        let english = ["macOS notifications: allowed", "Topics: 12345 (2 on)", "Paused: no"]
        XCTAssertEqual(Array(model.diagnostics.dropFirst()), english)
        XCTAssertEqual(model.previewDiagnostics, model.diagnostics)
        let copiedKitApp = FeedbackApp(name: "Example", slug: "example", repo: "example/project", diagnostics: { english })
        XCTAssertEqual(FeedbackClient.diagnostics(copiedKitApp, preview: true), FeedbackClient.diagnostics(copiedKitApp))
        let log = ["Recent send: 94% **raw**"]
        let url = FeedbackClient.githubURL(app, kind: model.kind, title: "Bug 1", details: "Some details", diagnostics: model.diagnostics, log: log)
        try withLanguage(["macOS notifications: allowed": "macOS 通知：已允许",
                          "Topics: %lld (%lld on)": "已开启 %2$lld 个，共 %1$lld 个主题",
                          "Paused: no": "未暂停", "bug": "错误", "Bug 1": "错误 1", "Recent send: 94% **raw**": "日志"]) {
            XCTAssertEqual(Array(model.previewDiagnostics.dropFirst()), ["macOS 通知：已允许", "已开启 \(2.formatted()) 个，共 \(12345.formatted()) 个主题", "未暂停"])
            XCTAssertEqual(Array(model.diagnostics.dropFirst()), english)
            XCTAssertEqual(model.kind.rawValue, "bug")
            XCTAssertEqual(FeedbackClient.githubURL(app, kind: model.kind, title: "Bug 1", details: "Some details",
                                                    diagnostics: model.diagnostics, log: log), url)
        }
    }

    func testUpdateVersionStaysSeparateFromTheMenuTitle() throws {
        let info = Updates.Info.shared
        let old = info.version
        defer { info.version = old }
        try withLanguage(["Install Update %@…": "安装更新 %@…", "Check for Updates…": "检查更新…", "1.12.3": "版本"]) {
            info.version = nil
            XCTAssertEqual(Updates.menuTitle, "检查更新…")
            info.version = "1.12.3"
            XCTAssertEqual(Updates.menuTitle, "安装更新 1.12.3…")
            XCTAssertEqual(Updates.availableVersion, "1.12.3")
        }
        XCTAssertEqual(Updates.menuTitle, "Install Update 1.12.3…")
    }

    func testUsageReportsTheFirstPreferredLanguageCode() throws {
        try withLanguage(["de": "德语", "lang": "语言", "pt": "葡萄牙语"]) {
            XCTAssertEqual(UsageData.reportLanguage(["de-DE", "en-US"]), "de")
            XCTAssertEqual(UsageData.reportLanguage(["pt-BR", "zh-Hans"]), "pt")
            XCTAssertEqual(UsageData.reportLanguage([]), "?")
        }
    }
}

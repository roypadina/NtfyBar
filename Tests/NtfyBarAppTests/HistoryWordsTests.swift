import Foundation
import NtfyBarCore
import XCTest
@testable import NtfyBarApp

final class HistoryWordsTests: XCTestCase {
    @MainActor
    func testNoticeAndReadSentencesInBothLanguages() throws {
        let date = Date(timeIntervalSince1970: 1_798_800_000)
        let until = date.addingTimeInterval(86_400)
        let when = "\(until.formatted(.dateTime.weekday(.abbreviated))) \(until.formatted(date: .omitted, time: .shortened))"
        let samples: [(NoticeStep, String?, String, String, String)] = [
            (NoticeStep(what: .closed, who: .you), "update", "You closed it", "You closed it", "你关闭了它"),
            (NoticeStep(at: date, what: .snoozed, who: .you, code: "updateLater", until: until), "update",
             "You put it off until %@", "You put it off until \(when)", "你将它推迟到了 \(when)"),
            (NoticeStep(what: .acted, who: .you, code: "updateOpened"), "update", "You opened What's New", "You opened What's New", "你打开了更新内容"),
            (NoticeStep(what: .joined, who: .app, code: "saved"), "files", "One more file was saved", "One more file was saved", "又保存了一个文件"),
            (NoticeStep(what: .acted, who: .you, code: "folder"), "files", "You opened the folder", "You opened the folder", "你打开了文件夹"),
            (NoticeStep(what: .acted, who: .you, code: "read"), nil, "You read it", "You read it", "你读了这条消息")
        ]
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Localizable.xcstrings"))
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        var chinese: [String: String] = [:]
        for (step, kind, key, english, _) in samples {
            XCTAssertEqual(StepWords.sentence(step, ownNoticeKind: kind), english)
            chinese[key] = try XCTUnwrap(catalog.strings[key]?.localizations?["zh-Hans"]?.stringUnit?.value)
        }
        try withLanguage(chinese) {
            for (step, kind, _, _, expected) in samples {
                XCTAssertEqual(StepWords.sentence(step, ownNoticeKind: kind), expected)
            }
        }
        XCTAssertEqual(StepWords.sentence(samples[3].0), "Its file was saved")
        XCTAssertEqual(StepWords.sentence(samples[4].0), "You opened its folder")
        XCTAssertEqual(StepWords.sentence(NoticeStep(what: .closed, who: .app)), "Closed by itself")
    }

    func testFilesTitleCountsJoinedSteps() {
        var note = NoticeEntry(kind: "files", title: "Files saved", refs: ["count": "2"],
                               steps: [NoticeStep(what: .shown, who: .app), NoticeStep(what: .acted, who: .you, code: "folder")])
        XCTAssertEqual(note.historyTitle, "2 files saved")
        let saved = NoticeStep(what: .joined, who: .app, code: "saved")
        note.steps += Array(repeating: saved, count: 46)
        XCTAssertEqual(note.historyTitle, "48 files saved")
        note.steps.append(saved)
        XCTAssertEqual(note.historyTitle, "Many files saved")
    }

    private struct Catalog: Decodable {
        struct Entry: Decodable {
            struct Translation: Decodable {
                struct Unit: Decodable { let value: String }
                let stringUnit: Unit?
            }
            let localizations: [String: Translation]?
        }
        let strings: [String: Entry]
    }
}

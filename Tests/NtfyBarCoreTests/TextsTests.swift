import XCTest
@testable import NtfyBarCore

/// XCTest, not Swift Testing: the language is global, and these run one after the other.
final class TextsTests: XCTestCase {
    func testEnglishIsTheCodeAndCountsStayPlain() {
        XCTAssertEqual(localized("\(12345) messages, 100% of \("50% %d **x**")"), "12345 messages, 100% of 50% %d **x**")
    }

    func testAnotherLanguageTakesItsTextAndNumbers() throws {
        try withLanguage(["%lld messages from %@": "来自 %2$@ 的 %1$lld 条消息"]) {
            XCTAssertEqual(localized("\(7) messages from \("Home")"), "来自 Home 的 7 条消息")
            XCTAssertEqual(localized("Not translated"), "Not translated")
        }
        XCTAssertEqual(localized("\(7) messages from \("Home")"), "7 messages from Home")
    }
}

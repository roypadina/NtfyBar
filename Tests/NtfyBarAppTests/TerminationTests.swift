import AppKit
import XCTest
@testable import NtfyBarApp

final class TerminationTests: XCTestCase {
    @MainActor
    func testAppDelegateHandlesQuitRequests() {
        XCTAssertTrue(AppDelegate().responds(to: #selector(NSApplicationDelegate.applicationShouldTerminate(_:))))
    }
}

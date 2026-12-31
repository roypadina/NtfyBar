import XCTest
@testable import NtfyBarApp

@MainActor
final class PopupSnoozeTests: XCTestCase {
    func testOnlyTheStillUnreadMessageReturnsAtExpiry() async {
        let snoozes = PopupSnoozes()
        var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
        snoozes.wait = { seconds in await withCheckedContinuation { waiting[seconds] = $0 } }
        var messages = ["unread": false, "read": false, "deleted": false]
        var shown: [String] = []
        for (key, seconds) in [("unread", 900), ("read", 3600), ("deleted", 14_400)] {
            snoozes.snooze(key, seconds: seconds, ifUnread: { messages[key] == false }, show: { shown.append(key) })
        }
        while waiting.count != 3 { await Task.yield() }
        XCTAssertTrue(snoozes.contains("unread"))
        XCTAssertEqual(shown, [])
        messages["read"] = true
        messages["deleted"] = nil
        for continuation in waiting.values { continuation.resume() }
        while messages.keys.contains(where: snoozes.contains) || snoozes.contains("deleted") { await Task.yield() }
        XCTAssertEqual(shown, ["unread"])
    }
}

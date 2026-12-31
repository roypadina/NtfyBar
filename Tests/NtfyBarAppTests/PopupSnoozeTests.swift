import NtfyBarCore
import XCTest
@testable import NtfyBarApp

@MainActor
final class PopupSnoozeTests: QACase {
    func testOnlyTheStillUnreadMessageReturnsAtExpiry() async {
        let snoozes = PopupSnoozes()
        var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
        snoozes.wait = { seconds in await withCheckedContinuation { waiting[seconds] = $0 } }
        var messages = ["unread": false, "read": false, "deleted": false]
        var shown: [String] = []
        for (key, seconds) in [("unread", 900), ("read", 3600), ("deleted", 14_400)] {
            snoozes.snooze(key, seconds: seconds, ifEligible: { messages[key] == false }, show: { shown.append(key) })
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

    func testExplicitReopenBypassesSnoozeAndCancelsItsTimer() async {
        let snoozes = PopupSnoozes()
        var timer: CheckedContinuation<Void, Never>?
        snoozes.wait = { _ in await withCheckedContinuation { timer = $0 } }
        let noReplay = expectation(description: "Cancelled snooze does not reopen")
        noReplay.isInverted = true
        snoozes.snooze("message", seconds: 900, ifEligible: { true }, show: { noReplay.fulfill() })
        while timer == nil { await Task.yield() }

        XCTAssertFalse(snoozes.allowsPopup("message", reopening: false))
        XCTAssertTrue(snoozes.allowsPopup("message", reopening: true))
        XCTAssertFalse(snoozes.contains("message"))
        timer?.resume()
        await fulfillment(of: [noReplay], timeout: 0.1)
    }

    func testSnoozedPopupRechecksMutePauseAndChangesDuringNoScreenRetry() async throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        let message = app.add("message")
        let content = PopupContent.forMessage(app.model.request(for: message))
        let canReplay = try XCTUnwrap(app.model.performer.replayCheck(for: content))
        let unread = try XCTUnwrap(app.model.performer.unreadCheck(for: content))
        let eligible = { canReplay() && unread() }
        let snoozes = PopupSnoozes()
        snoozes.wait = { _ in }
        var shown = false
        let show = { shown = true }
        XCTAssertTrue(eligible())

        for pause in [false, true] {
            snoozes.snooze(content.key, seconds: 900, ifEligible: eligible, show: show)
            try app.engine.update {
                if pause { $0.pausedUntil = .distantFuture } else { $0.topics[0].mutedUntil = .distantFuture }
            }
            while snoozes.contains(content.key) { await Task.yield() }
            XCTAssertFalse(shown)
            try app.engine.update { $0.pausedUntil = nil; $0.topics[0].mutedUntil = nil }
        }

        XCTAssertTrue(eligible())
        let readRetry = snoozes.retry(ifEligible: eligible, show: show)
        app.engine.markRead(message)
        await readRetry.value
        XCTAssertFalse(shown)

        app.engine.markUnread(message)
        let deletedRetry = snoozes.retry(ifEligible: eligible, show: show)
        app.engine.delete(message)
        await deletedRetry.value
        XCTAssertFalse(shown)
    }
}

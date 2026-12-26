import AppKit
import NtfyBarCore
import XCTest
@testable import NtfyBarApp

/// K — the panel's keys, as real keyDown events into a window that is never shown.
@MainActor
final class PanelKeysQATests: QACase {
    /// K-01: Backspace, forward Delete and Backspace with Caps Lock on delete the selected message.
    func test_K01_realDeleteKeysDeleteTheSelectedMessage() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        for i in 1...4 { app.add("m\(i)") }
        let list = app.list(), host = QAHost(panel: list)
        defer { host.close() }

        list.cursor = list.messages[0].id
        host.wait()
        let id = list.messages[0].ntfy.id
        host.press(.r)
        XCTAssertEqual(app.history[id], true, "HARNESS: the key r did not reach the list")

        func press(_ key: QAHost.Key, adding flags: NSEvent.ModifierFlags = []) -> Bool {
            let target = list.messages[1], count = app.history.count
            list.cursor = target.id
            host.wait()
            host.press(key, adding: flags)
            return app.history[target.ntfy.id] == nil && app.history.count == count - 1 && app.model.undo.offer?.text == "Deleted: \(target.titleOrBody)"
        }
        let backspace = press(.backspace), forward = press(.forwardDelete), capsLock = press(.backspace, adding: .capsLock)
        evidence("then-keys.txt", "deleted the selected message and offered Undo:\nBackspace (51, U+007F): \(backspace)\nforward Delete (117, U+F728, fn): \(forward)\nBackspace + Caps Lock: \(capsLock)\nleft: \(app.history.keys.sorted())")
        XCTAssertTrue(backspace, "Backspace deletes the selected message")
        XCTAssertTrue(forward, "forward Delete deletes the selected message")
        XCTAssertTrue(capsLock, "Backspace with Caps Lock on deletes the selected message")
    }

    /// K-02: arrows, Space, Return, C and R; Caps Lock + R marks and deletes nothing, Command+Backspace deletes nothing.
    func test_K02_arrowsSpaceReturnCopyAndRead() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        for i in 1...3 { app.add("m\(i)") }
        let list = app.list(), host = QAHost(panel: list)
        defer { host.close() }
        let ids = list.messages.map(\.id)
        var log: [String] = []
        func press(_ key: QAHost.Key) {
            host.press(key)
            log.append("\(key): cursor \(list.cursor.flatMap(ids.firstIndex) ?? -1), open \(list.open.flatMap(ids.firstIndex) ?? -1), read \(app.history.filter(\.value).keys.sorted())")
        }
        defer { evidence("then-keys.txt", log.joined(separator: "\n")) }

        press(.down)
        XCTAssertEqual(list.cursor, ids[0])
        press(.down)
        XCTAssertEqual(list.cursor, ids[1])
        press(.up)
        XCTAssertEqual(list.cursor, ids[0])
        press(.space)
        XCTAssertEqual(list.open, ids[0])
        XCTAssertEqual(app.history["m3"], true, "opening reads it")
        press(.space)
        XCTAssertNil(list.open)
        press(.enter)
        XCTAssertEqual(list.open, ids[0], "Return opens a message without a link")
        press(.c)
        XCTAssertEqual(app.pasteboard.string(forType: .string), "Body m3")
        press(.r)
        XCTAssertEqual(app.history["m3"], false, "R marks it unread")
        press(.r)
        XCTAssertEqual(app.history["m3"], true, "R marks it read")
        press(.capsR)
        XCTAssertEqual(app.history["m3"], false, "Caps Lock + R marks it unread")
        XCTAssertEqual(app.history.count, 3, "and deletes nothing")
        host.press(.backspace, adding: .command)
        XCTAssertEqual(app.history.count, 3, "Command+Backspace deletes nothing")
    }

    /// K-03: under the Unread filter, R moves the cursor to the next card (the one above for the last).
    func test_K03_markReadUnderUnreadFilterKeepsTheCursorInPlace() throws {
        var lines: [String] = []
        func run(downs: Int) throws -> (cursor: String?, expected: String) {
            let app = try QAApp(sandbox: sandbox)
            defer { app.close() }
            for i in 1...4 { app.add("m\(i)") }
            let list = app.list()
            list.filter.unreadOnly = true
            let host = QAHost(panel: list)
            defer { host.close() }
            for _ in 0..<downs { host.press(.down) }
            let shown = list.messages
            XCTAssertEqual(list.cursor, shown[downs - 1].id, "HARNESS: the arrows did not set the cursor")
            host.press(.r)
            XCTAssertEqual(app.history[shown[downs - 1].ntfy.id], true, "HARNESS: R did not mark it read")
            XCTAssertFalse(list.messages.contains { $0.id == shown[downs - 1].id }, "HARNESS: still listed under Unread")
            let expected = shown[downs < shown.count ? downs : downs - 2]
            lines.append("cursor on card \(downs) of 4, R -> cursor \(list.cursor.flatMap { id in shown.first { $0.id == id }?.ntfy.id } ?? "nil"), expected \(expected.ntfy.id)")
            return (list.cursor, expected.id)
        }
        let second = try run(downs: 2), last = try run(downs: 4)
        evidence("then-cursor.txt", lines.joined(separator: "\n"))
        knownBug("K-03", "RecentList.reload clears a cursor whose row left the list") {
            XCTAssertEqual(second.cursor, second.expected, "second card: the cursor goes to the card below")
            XCTAssertEqual(last.cursor, last.expected, "last card: the cursor goes to the card above")
        }
    }
}

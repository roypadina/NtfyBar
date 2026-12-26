import NtfyBarCore
import XCTest
@testable import NtfyBarApp

/// U — what the ten-second Undo takes back.
@MainActor
final class UndoQATests: QACase {
    /// U-01: Undo of a delete does not bring back a message of a topic removed meanwhile.
    func test_U01_undoNeverBringsBackAMessageOfARemovedTopic() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        let a = app.add("a1"), b = app.add("b1", topic: 1), gone = app.topics[0].id
        app.model.delete(a)
        XCTAssertNotNil(app.model.undo.offer, "HARNESS: no Undo offered")

        // As Settings removes a topic (TopicsTab.removeSelected).
        try app.engine.update { $0.topics.removeAll { $0.id == gone } }
        app.engine.clearHistory(topicId: gone)
        try app.engine.updateRules { RulesFile.detachTopic(gone, from: &$0) }
        app.model.undo.undo()

        let history = app.history, counted = app.engine.panelUnread.filter { $0.topicId == gone }.reduce(0) { $0 + $1.count }
        app.model.delete(b)
        app.model.undo.undo()
        evidence("then-history.txt", "after Undo of the removed topic's message: \(history), counted on the bell for it: \(counted)\nafter delete + Undo in the kept topic: \(app.history)")
        knownBug("U-01", "Engine.restore inserts without checking the topic exists") {
            XCTAssertNil(history["a1"], "a removed topic's message stays gone")
            XCTAssertEqual(counted, 0, "and is not counted on the bell")
        }
        XCTAssertNotNil(app.history["b1"], "a kept topic's message still comes back")
    }

    /// U-02: Undo takes back the last action only, once, while it is offered.
    func test_U02_undoTakesBackTheLastActionOnceWhileOffered() async throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        app.add("a0", read: true)
        for i in 1...3 { app.add("a\(i)") }
        let b = app.add("b1", topic: 1), filterA = HistoryFilter(topicId: app.topics[0].id)
        var lines = ["given: \(app.history)"]
        defer { evidence("then-history.txt", lines.joined(separator: "\n")) }

        app.model.markRead(filterA)
        XCTAssertEqual(app.history.filter { !$0.value }.keys.sorted(), ["b1"], "HARNESS: Mark Read on topic A")
        app.add("a4")
        app.model.undo.undo()
        lines.append("Mark Read A, a4 arrives, Undo: \(app.history)")
        XCTAssertEqual(app.history, ["a0": true, "a1": false, "a2": false, "a3": false, "a4": false, "b1": false])

        app.model.markRead(filterA)
        app.model.delete(b)
        app.model.undo.undo()
        lines.append("Mark Read A, delete b1, Undo: \(app.history)")
        XCTAssertEqual(app.history, ["a0": true, "a1": true, "a2": true, "a3": true, "a4": true, "b1": false], "only b1 comes back")
        app.model.undo.undo()
        XCTAssertEqual(app.history, ["a0": true, "a1": true, "a2": true, "a3": true, "a4": true, "b1": false], "a second Undo does nothing")

        app.model.undo.seconds = 0.05
        app.model.delete(try XCTUnwrap(app.engine.history.message(topicId: app.topics[0].id, id: "a1")))
        XCTAssertNotNil(app.model.undo.offer)
        let expired = await qaEventually { app.model.undo.offer == nil }
        XCTAssertTrue(expired, "the offer ends")
        app.model.undo.undo()
        lines.append("delete a1, offer expired, Undo: \(app.history)")
        XCTAssertNil(app.history["a1"], "after expiry it stays deleted")
    }
}

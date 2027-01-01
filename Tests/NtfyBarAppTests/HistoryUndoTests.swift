import Foundation
import NtfyBarCore
import XCTest
@testable import NtfyBarApp

@MainActor
final class HistoryUndoTests: QACase {
    func testClearCancelsDeleteUndo() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        let message = app.add("deleted")
        app.model.delete(message)
        XCTAssertNotNil(app.model.undo.offer)
        XCTAssertTrue(app.engine.clearHistory(topicId: nil))
        app.model.undo.undo()
        XCTAssertTrue(app.history.isEmpty)
    }

    func testClearCancelsBulkReadUndoBeforeRowIDsAreReused() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        app.add("old")
        app.model.markRead(HistoryFilter())
        XCTAssertNotNil(app.model.undo.offer)
        XCTAssertTrue(app.engine.clearHistory(topicId: nil))
        app.add("new", read: true)
        app.model.undo.undo()
        XCTAssertEqual(app.history, ["new": true])
    }

    func testDeleteUndoRestoresTheReadFlagAndSteps() throws {
        let app = try QAApp(sandbox: sandbox)
        defer { app.close() }
        let message = app.add("deleted", read: true)
        let step = NoticeStep(at: Date(timeIntervalSince1970: 1_700_000_000), what: .shown, who: .app, code: "banner")
        app.engine.record(step, topicId: message.topicId, id: message.ntfy.id)
        app.model.delete(message)
        XCTAssertTrue(app.engine.history.steps(for: [message]).isEmpty)
        app.model.undo.undo()
        XCTAssertEqual(app.history, ["deleted": true])
        XCTAssertEqual(app.engine.history.steps(for: [message])[message.id], [step])
    }
}

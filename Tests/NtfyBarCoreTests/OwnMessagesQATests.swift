import Foundation
import XCTest
@testable import NtfyBarCore

@MainActor
final class OwnMessagesQATests: QACase {
    func test_OW05_aPendingSendNeverTakesAnotherTopicsMessage() async throws {
        let rig = OwnRig(dir: sandbox, topics: ["qa-a", "qa-b"])
        let other = rig.line("onB", "same", topic: 1), echo = rig.line("onA", "same", topic: 0)
        let release = Flag()
        // The answer never comes: the send stays without an id while both messages arrive, B's first.
        rig.serve([.until { release.value }, .line(other), .line(echo)]) { _ in [.delay(30), .status(200), .end] }
        let (e, log) = try rig.launch()
        e.start()
        defer { e.stop() }
        let topicA = rig.topics[0].id
        let sending = Task { try await e.send([.text("same")], topicId: topicA, title: "Demo Mac", tags: [], priority: 3) }
        defer { sending.cancel() }
        let posted = await eventually { StubProtocol.requests(rig.host).contains { $0.httpMethod == "POST" } }
        XCTAssert(posted, "HARNESS: no publish request")
        release.set()
        let stored = await eventually { e.history.count() == 2 }
        XCTAssert(stored, "HARNESS: \(e.history.count()) stored")
        evidence("when-stream.txt", other + "\n" + echo)
        evidence("then-effects.txt", "notified \(log.notified), sent \(rig.sent(e))")
        XCTAssertEqual(log.notified, ["onB"])
        XCTAssertEqual(rig.sent(e), ["onA"])
    }
}

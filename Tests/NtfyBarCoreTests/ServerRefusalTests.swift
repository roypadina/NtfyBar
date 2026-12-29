import Foundation
import XCTest
@testable import NtfyBarCore

@MainActor
final class ServerRefusalTests: XCTestCase {
    func testEachServerWarnsOnceUntilConnectedOrItsSettingsChange() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory())
            .appendingPathComponent("server-refusal-\(UUID().uuidString)")
        let store = ConfigStore(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = ServerConfig(url: "https://a.example"), b = ServerConfig(url: "https://b.example")
        var config = Config()
        config.servers = [a, b]
        try store.saveConfig(config)
        let engine = try Engine(store: store)
        var notices: [NotificationText] = []
        engine.onServerRefusal = { notices.append($0) }
        engine.streamChanged(.authFailed(status: 401), serverId: a.id)
        engine.streamChanged(.connecting, serverId: a.id)
        engine.streamChanged(.redirected(status: 307), serverId: a.id)
        XCTAssertEqual(notices, [.init(title: "NtfyBar can't receive", body: "The server refused the sign-in. Check Settings.")])
        engine.streamChanged(.redirected(status: 307), serverId: b.id)
        XCTAssertEqual(notices.count, 2)
        XCTAssertEqual(notices.last?.body, "Server redirects — enter its final URL in Settings › Servers")
        engine.streamChanged(.connected, serverId: a.id)
        engine.streamChanged(.authFailed(status: 403), serverId: a.id)
        XCTAssertEqual(notices.count, 3)
        try engine.update { $0.servers[0].auth = .token("tk_example") }
        engine.streamChanged(.stopped, serverId: a.id)
        engine.streamChanged(.connecting, serverId: a.id)
        engine.streamChanged(.authFailed(status: 403), serverId: a.id)
        engine.streamChanged(.redirected(status: 307), serverId: b.id)
        XCTAssertEqual(notices.count, 4)
        try engine.update { $0.servers[1].url += "/ntfy" }
        engine.streamChanged(.redirected(status: 307), serverId: b.id)
        XCTAssertEqual(notices.count, 5)
    }
}

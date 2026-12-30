import Foundation
import XCTest
@testable import NtfyBarCore

/// The `OwnEchoTests` pattern: one stubbed server with the given topics, a movable clock, publishes answered by
/// script and the lines the stream delivers chosen by the test.
@MainActor
struct OwnRig {
    let host = uniqueHost()
    let clock: QAClock
    let start: Date
    let dir: URL
    let topics: [(id: UUID, name: String)]

    init(dir: URL, topics: [String] = ["qa-own"]) {
        let now = Date()
        start = now
        clock = QAClock(now)
        self.dir = dir
        self.topics = topics.map { (UUID(), $0) }
    }

    /// Writes the config once: a second launch on the same folder is a restart.
    func launch(configure: (inout Config) -> Void = { _ in }) throws -> (Engine, EffectLog) {
        let store = ConfigStore(directory: dir)
        if !FileManager.default.fileExists(atPath: store.configURL.path) {
            var c = Config()
            c.servers = [ServerConfig(url: "https://\(host)")]
            c.topics = topics.map { TopicConfig(id: $0.id, serverId: c.servers[0].id, topic: $0.name, label: $0.name) }
            configure(&c)
            try store.saveConfig(c)
        }
        let e = try Engine(store: store, session: StubProtocol.session(), now: { [clock] in clock.now })
        let log = EffectLog()
        e.onEffects = { log.all += $0 }
        return (e, log)
    }

    /// `publish` gets the number of the send, 1 first. Every connection gets the open line, then `stream`.
    func serve(_ stream: [StubProtocol.Step] = [], publish: @escaping @Sendable (Int) -> [StubProtocol.Step]) {
        let open = openLine(time: Int64(start.timeIntervalSince1970), topic: topics[0].name)
        StubProtocol.register(host) { req, _ in
            if req.httpMethod == "GET" { return [.status(200), .line(open)] + stream }
            return publish(StubProtocol.requests(req.url!.host!).filter { $0.httpMethod != "GET" }.count)
        }
    }

    /// `tags: []` is a message without tags, as from a phone or `curl`.
    func line(_ id: String, _ message: String, topic: Int = 0, title: String? = "Demo Mac",
              tags: [String] = ["ntfybar-mac"], after seconds: Int64 = 1) -> String {
        ntfyLine(id: id, time: Int64(start.timeIntervalSince1970) + seconds, topic: topics[topic].name, title: title,
                 message: message, extra: tags.isEmpty ? [:] : ["tags": tags])
    }

    /// The ids of the stored messages marked as sent.
    func sent(_ e: Engine) -> [String] { e.history.recent(limit: 50).filter(\.sent).map(\.ntfy.id).sorted() }
}

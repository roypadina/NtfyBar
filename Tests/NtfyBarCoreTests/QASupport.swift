import Foundation
import SQLite3
import XCTest
@testable import NtfyBarCore

/// Collects what the engine asked the app to do.
@MainActor
final class EffectLog {
    var all: [Effect] = []
    var notified: [String] { all.compactMap { if case let .notify(m, _) = $0 { m.ntfy.id } else { nil } } }
    var copies: [String] { all.compactMap { if case let .copy(s) = $0 { s } else { nil } } }
    var summaries: [Int] { all.compactMap { if case let .summaryNotification(_, _, n) = $0 { n } else { nil } } }
}

/// Injectable engine clock: tests move time instead of sleeping.
final class QAClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ start: Date = Date()) { date = start }
    var now: Date { lock.withLock { date } }
    func advance(by seconds: Double) { lock.withLock { date = date.addingTimeInterval(seconds) } }
}

/// Engine on a stubbed server (one server, one topic), state only under `dir`, fast timing.
/// `cursor` seeds state.json's lastEventTime for the server.
@MainActor
func makeQAEngine(dir: URL, host: String, topic: String, topicId: UUID, cursor: Int64? = nil,
                  now: @escaping @Sendable () -> Date = { Date() },
                  configure: (inout Config) -> Void = { _ in }) throws -> (Engine, EffectLog) {
    let store = ConfigStore(directory: dir)
    var c = Config()
    c.servers = [ServerConfig(url: "https://\(host)")]
    c.topics = [TopicConfig(id: topicId, serverId: c.servers[0].id, topic: topic, label: "Demo")]
    configure(&c)
    try store.saveConfig(c)
    if let cursor {
        var s = StreamState()
        s.lastEventTime[c.servers[0].id.uuidString] = cursor
        try store.saveState(s)
    }
    let e = try Engine(store: store, session: StubProtocol.session(),
                       timing: .init(keepaliveTimeout: 90, watchdogInterval: 0.05, backoff: Backoff(base: 0.05, cap: 0.2)),
                       catchUpDebounce: 0.2, now: now)
    let log = EffectLog()
    e.onEffects = { log.all += $0 }
    return (e, log)
}

/// The `since` query value of a stream request, nil when absent.
func since(_ request: URLRequest) -> Int64? {
    URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
        .first { $0.name == "since" }?.value.flatMap { Int64($0) }
}

/// ntfy contract: messages with time >= since; nothing when the request has no `since`.
func replay(_ request: URLRequest, topic: String, _ messages: [(id: String, time: Int64)]) -> [StubProtocol.Step] {
    guard let s = since(request) else { return [] }
    return messages.filter { $0.time >= s }.map { .line(ntfyLine(id: $0.id, time: $0.time, topic: topic)) }
}

/// Makes inserts of one message id fail, through a second SQLite connection (no app change).
struct HistoryFault {
    let url: URL
    init(_ store: ConfigStore) { url = store.historyURL }

    func failInserts(id: String) {
        exec("CREATE TRIGGER qa_fail BEFORE INSERT ON messages WHEN NEW.id = '\(id)' BEGIN SELECT RAISE(ABORT, 'qa'); END")
    }
    func heal() { exec("DROP TRIGGER IF EXISTS qa_fail") }

    // One short-lived connection per call, closed before returning: no lock can fake a .failed.
    private func exec(_ sql: String) {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { XCTFail("HARNESS: cannot open history db"); return }
        sqlite3_busy_timeout(db, 2000)
        if sqlite3_exec(db, sql, nil, nil, nil) != SQLITE_OK {
            XCTFail("HARNESS: \(String(cString: sqlite3_errmsg(db)))")
        }
    }
}

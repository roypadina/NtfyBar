import Foundation
import SQLite3

public enum InsertResult: Equatable, Sendable {
    case inserted, duplicate, failed
}

public enum HistoryError: Error, Equatable {
    case open(String)
    case sql(String)
}

/// Which messages a list shows. The search text is not saved: a filter nobody sees would hide new messages.
public struct HistoryFilter: Codable, Equatable, Sendable {
    public var topicId: UUID?
    public var unreadOnly = false
    public var text = ""
    /// Topics left out while no single one is chosen. Not saved: the config says which (`TopicConfig.inPanel`).
    public var hidden: Set<UUID> = []

    public init(topicId: UUID? = nil, unreadOnly: Bool = false, text: String = "") {
        (self.topicId, self.unreadOnly, self.text) = (topicId, unreadOnly, text)
    }

    private enum CodingKeys: String, CodingKey { case topicId, unreadOnly }
}

/// Unread messages of one topic at one priority.
public struct UnreadCount: Equatable, Sendable {
    public var topicId: UUID, priority: Int, count: Int

    public init(topicId: UUID, priority: Int, count: Int) { (self.topicId, self.priority, self.count) = (topicId, priority, count) }
}

/// Message history in SQLite (WAL, file mode 600). Plaintext on purpose — documented in the README.
/// The primary key (topic_id, id) is also the dedupe: `insert` returns false for a message we
/// already have, which is how replays after a reconnect are recognised.
@MainActor
public final class HistoryStore {
    nonisolated(unsafe) private var db: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(db)
            db = nil
            throw HistoryError.open(msg)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try exec("PRAGMA journal_mode=WAL")
        try exec("""
            CREATE TABLE IF NOT EXISTS messages (
              topic_id TEXT NOT NULL, id TEXT NOT NULL, time INTEGER NOT NULL, received_at REAL NOT NULL,
              priority INTEGER NOT NULL, title TEXT, message TEXT, json TEXT NOT NULL,
              catch_up INTEGER NOT NULL DEFAULT 0, read INTEGER NOT NULL DEFAULT 0,
              PRIMARY KEY (topic_id, id))
            """)
        try exec("""
            CREATE TABLE IF NOT EXISTS deleted (
                topic_id TEXT NOT NULL, id TEXT NOT NULL, time INTEGER NOT NULL,
                replay INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (topic_id, id))
            """)
        var hasReplayColumn = false
        each("PRAGMA table_info(deleted)", []) {
            if let name = sqlite3_column_text($0, 1), String(cString: name) == "replay" { hasReplayColumn = true }
        }
        if !hasReplayColumn { try exec("ALTER TABLE deleted ADD COLUMN replay INTEGER NOT NULL DEFAULT 0") }
        try exec("CREATE INDEX IF NOT EXISTS deleted_topic_time ON deleted(topic_id, time)")
        try exec("CREATE INDEX IF NOT EXISTS messages_topic_time ON messages(topic_id, time)")
        try exec("CREATE INDEX IF NOT EXISTS messages_time ON messages(time)")  // the bell's panel: every topic by time
    }

    deinit { sqlite3_close(db) }

    // MARK: writes

    /// `.duplicate` when (topicId, id) is already stored; `.failed` on a database error.
    @discardableResult
    public func insert(_ m: Message) -> InsertResult {
        let sql = """
            INSERT OR IGNORE INTO messages (topic_id, id, time, received_at, priority, title, message, json, catch_up, read)
            SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10 WHERE NOT EXISTS (SELECT 1 FROM deleted WHERE topic_id = ?1 AND id = ?2)
            """
        let ok = run(sql, [.text(m.topicId.uuidString), .text(m.ntfy.id), .int(m.ntfy.time),
                           .real(m.receivedAt.timeIntervalSince1970), .int(Int64(m.priority)), .textOrNull(m.title),
                           .text(m.body), .text(m.raw), .int(m.isCatchUp ? 1 : 0), .int(m.read ? 1 : 0)])
        guard ok else { return .failed }
        return sqlite3_changes(db) == 1 ? .inserted : .duplicate
    }

    /// Closes the database; every later call fails cleanly (tests use this to simulate a broken store).
    public func close() {
        sqlite3_close(db)
        db = nil
    }

    /// topicId nil = every topic; id nil = every message of the topic(s).
    public func markRead(topicId: UUID? = nil, id: String? = nil) {
        var sql = "UPDATE messages SET read = 1 WHERE read = 0"
        var args: [SQLValue] = []
        if let topicId { sql += " AND topic_id = ?"; args.append(.text(topicId.uuidString)) }
        if let id { sql += " AND id = ?"; args.append(.text(id)) }
        run(sql, args)
    }

    /// Marks what `filter` lets through and gives back which ones, for Undo (`markUnread`).
    /// `times`: only these (a day). `olderThan`: only what a list shows below that message.
    @discardableResult
    public func markRead(matching filter: HistoryFilter, times: Range<Int64>? = nil, olderThan: Message? = nil) -> [Int64] {
        let (clause, args) = Self.clause(filter, times: times, before: olderThan)
        var rows: [Int64] = []
        each("UPDATE messages SET read = 1 WHERE read = 0 AND \(clause) RETURNING rowid", args) { rows.append(sqlite3_column_int64($0, 0)) }
        return rows
    }

    public func markUnread(rows: [Int64]) {
        for start in stride(from: 0, to: rows.count, by: 5000) {  // far below SQLite's limit for one statement
            run("UPDATE messages SET read = 0 WHERE rowid IN (\(rows[start..<min(start + 5000, rows.count)].map(String.init).joined(separator: ",")))", [])
        }
    }

    public func markUnread(_ m: Message) {
        run("UPDATE messages SET read = 0 WHERE topic_id = ? AND id = ?", [.text(m.topicId.uuidString), .text(m.ntfy.id)])
    }

    /// Its id is kept until the topic's retention is over: a reconnect asks for the newest message again, and it must not come back.
    public func delete(_ m: Message) {
        run("INSERT OR REPLACE INTO deleted (topic_id, id, time) VALUES (?, ?, ?)", [.text(m.topicId.uuidString), .text(m.ntfy.id), .int(m.ntfy.time)])
        run("DELETE FROM messages WHERE topic_id = ? AND id = ?", [.text(m.topicId.uuidString), .text(m.ntfy.id)])
    }

    /// Undo of `delete`.
    public func restore(_ m: Message) {
        run("DELETE FROM deleted WHERE topic_id = ? AND id = ?", [.text(m.topicId.uuidString), .text(m.ntfy.id)])
        insert(m)
    }

    /// Keeps the newest `keep` messages of the topic and drops anything older than `days`.
    public func purge(topicId: UUID, keep: Int, days: Int, now: Date = Date()) {
        let cutoff = Int64(now.timeIntervalSince1970) - Int64(days) * 86_400
        discard(where: """
            m.topic_id = ?1 AND (m.time < ?2 OR m.rowid NOT IN (
              SELECT rowid FROM messages WHERE topic_id = ?1 ORDER BY time DESC, rowid DESC LIMIT ?3))
            """, args: [.text(topicId.uuidString), .int(cutoff), .int(Int64(max(keep, 0)))])
        run("DELETE FROM deleted WHERE topic_id = ?1 AND time < ?2 AND replay = 0", [.text(topicId.uuidString), .int(cutoff)])
    }

    /// topicId nil = everything.
    public func clear(topicId: UUID? = nil) {
        if let topicId {
            discard(where: "m.topic_id = ?1", args: [.text(topicId.uuidString)])
        } else {
            discard(where: "1", args: [])
        }
    }

    func removeTopic(_ topicId: UUID) {
        let args: [SQLValue] = [.text(topicId.uuidString)]
        transaction {
            run("DELETE FROM messages WHERE topic_id = ?1", args)
                && run("DELETE FROM deleted WHERE topic_id = ?1", args)
        }
    }

    private func discard(where selection: String, args: [SQLValue]) {
        let newest = """
            MAX(COALESCE((SELECT MAX(time) FROM messages WHERE topic_id = m.topic_id), m.time),
                COALESCE((SELECT MAX(time) FROM deleted WHERE topic_id = m.topic_id), m.time))
            """
        let topic = args.isEmpty ? "1" : "m.topic_id = ?1"
        // Inclusive replay can still reach the most recent discarded rows.
        transaction {
            run("""
                INSERT OR IGNORE INTO deleted (topic_id, id, time, replay)
                SELECT m.topic_id, m.id, m.time, 1 FROM messages AS m
                WHERE (\(selection)) AND m.time >= \(newest) - 60
                """, args)
                && run("DELETE FROM deleted AS m WHERE \(topic) AND m.replay = 1 AND m.time < \(newest) - 60", Array(args.prefix(1)))
                && run("DELETE FROM messages AS m WHERE \(selection)", args)
        }
    }

    private func transaction(_ changes: () -> Bool) {
        guard run("BEGIN IMMEDIATE", []) else { return }
        if !changes() || !run("COMMIT", []) { run("ROLLBACK", []) }
    }

    // MARK: reads (newest first)

    public func recent(topicId: UUID? = nil, limit: Int) -> [Message] {
        if let topicId {
            return query("SELECT \(Self.columns) FROM messages WHERE topic_id = ? ORDER BY time DESC, rowid DESC LIMIT ?",
                         [.text(topicId.uuidString), .int(Int64(limit))])
        }
        return query("SELECT \(Self.columns) FROM messages ORDER BY received_at DESC, rowid DESC LIMIT ?", [.int(Int64(limit))])
    }

    public func message(topicId: UUID, id: String) -> Message? {
        query("SELECT \(Self.columns) FROM messages WHERE topic_id = ? AND id = ?", [.text(topicId.uuidString), .text(id)]).first
    }

    /// Messages strictly older than `before` (unix seconds).
    public func older(topicId: UUID, before: Int64, limit: Int) -> [Message] {
        query("SELECT \(Self.columns) FROM messages WHERE topic_id = ? AND time < ? ORDER BY time DESC, rowid DESC LIMIT ?",
              [.text(topicId.uuidString), .int(before), .int(Int64(limit))])
    }

    /// Messages strictly newer than `after` (unix seconds), still newest first.
    public func newer(topicId: UUID, after: Int64, limit: Int) -> [Message] {
        query("""
            SELECT * FROM (SELECT \(Self.columns), time AS t, rowid AS r FROM messages WHERE topic_id = ? AND time > ?
            ORDER BY time ASC, rowid ASC LIMIT ?) ORDER BY t DESC, r DESC
            """, [.text(topicId.uuidString), .int(after), .int(Int64(limit))])
    }

    /// Case-insensitive substring match on title and body.
    public func search(_ text: String, topicId: UUID? = nil, limit: Int) -> [Message] {
        page(HistoryFilter(topicId: topicId, text: text), limit: limit)
    }

    /// One page of the messages `filter` lets through, by their own time. `before`: the last message of the page above.
    public func page(_ filter: HistoryFilter, before: Message? = nil, limit: Int) -> [Message] {
        let (clause, args) = Self.clause(filter, before: before)
        return query("SELECT \(Self.columns) FROM messages WHERE \(clause) ORDER BY time DESC, rowid DESC LIMIT \(max(0, limit))", args)
    }

    public func unread() -> [UnreadCount] {
        var out: [UnreadCount] = []
        each("SELECT topic_id, priority, COUNT(*) FROM messages WHERE read = 0 GROUP BY topic_id, priority", []) { stmt in
            guard let text = sqlite3_column_text(stmt, 0), let topicId = UUID(uuidString: String(cString: text)) else { return }
            out.append(UnreadCount(topicId: topicId, priority: Int(sqlite3_column_int64(stmt, 1)), count: Int(sqlite3_column_int64(stmt, 2))))
        }
        return out
    }

    public func unreadCount(matching filter: HistoryFilter, olderThan: Message? = nil) -> Int {
        let (clause, args) = Self.clause(filter, before: olderThan)
        var count = 0
        each("SELECT COUNT(*) FROM messages WHERE read = 0 AND \(clause)", args) { count = Int(sqlite3_column_int64($0, 0)) }
        return count
    }

    private static func clause(_ filter: HistoryFilter, times: Range<Int64>? = nil, before: Message? = nil) -> (String, [SQLValue]) {
        var parts = ["1"], args: [SQLValue] = []
        if let topicId = filter.topicId { parts.append("topic_id = ?"); args.append(.text(topicId.uuidString)) } else if !filter.hidden.isEmpty {
            parts.append("topic_id NOT IN (\(filter.hidden.map { "'\($0.uuidString)'" }.joined(separator: ",")))")
        }
        if filter.unreadOnly { parts.append("read = 0") }
        if !filter.text.isEmpty {
            let pattern = "%" + filter.text.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
            parts.append("(title LIKE ? ESCAPE '\\' OR message LIKE ? ESCAPE '\\')")
            args += [.text(pattern), .text(pattern)]
        }
        if let times { parts.append("time >= ? AND time < ?"); args += [.int(times.lowerBound), .int(times.upperBound)] }
        if let before {
            parts.append("(time, rowid) < (?, (SELECT rowid FROM messages WHERE topic_id = ? AND id = ?))")
            args += [.int(before.ntfy.time), .text(before.topicId.uuidString), .text(before.ntfy.id)]
        }
        return (parts.joined(separator: " AND "), args)
    }

    public func unreadCount(topicId: UUID? = nil) -> Int {
        var sql = "SELECT COUNT(*) FROM messages WHERE read = 0"
        var args: [SQLValue] = []
        if let topicId { sql += " AND topic_id = ?"; args.append(.text(topicId.uuidString)) }
        var count = 0
        each(sql, args) { count = Int(sqlite3_column_int64($0, 0)) }
        return count
    }

    public func count(topicId: UUID? = nil) -> Int {
        var count = 0
        if let topicId {
            each("SELECT COUNT(*) FROM messages WHERE topic_id = ?", [.text(topicId.uuidString)]) { count = Int(sqlite3_column_int64($0, 0)) }
        } else {
            each("SELECT COUNT(*) FROM messages", []) { count = Int(sqlite3_column_int64($0, 0)) }
        }
        return count
    }

    // MARK: SQLite plumbing

    enum SQLValue {
        case text(String), textOrNull(String?), int(Int64), real(Double)
    }

    private static let columns = "topic_id, json, received_at, catch_up, read"

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw HistoryError.sql(String(cString: sqlite3_errmsg(db)))
        }
    }

    @discardableResult
    private func run(_ sql: String, _ args: [SQLValue]) -> Bool {
        var ok = false
        each(sql, args, row: { _ in }, done: { ok = $0 })
        return ok
    }

    private func query(_ sql: String, _ args: [SQLValue]) -> [Message] {
        var out: [Message] = []
        each(sql, args) { stmt in
            guard let topicText = sqlite3_column_text(stmt, 0), let topicId = UUID(uuidString: String(cString: topicText)),
                  let jsonText = sqlite3_column_text(stmt, 1) else { return }
            let raw = String(cString: jsonText)
            guard let ntfy = try? JSONDecoder().decode(NtfyMessage.self, from: Data(raw.utf8)) else { return }
            out.append(Message(topicId: topicId, ntfy: ntfy,
                               receivedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                               isCatchUp: sqlite3_column_int(stmt, 3) != 0, read: sqlite3_column_int(stmt, 4) != 0,
                               raw: raw))
        }
        return out
    }

    private func each(_ sql: String, _ args: [SQLValue], row: (OpaquePointer) -> Void, done: (Bool) -> Void = { _ in }) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            Log.history.error("prepare failed: \(String(cString: sqlite3_errmsg(self.db)), privacy: .public)")
            done(false)
            return
        }
        defer { sqlite3_finalize(stmt) }
        for (i, arg) in args.enumerated() {
            let idx = Int32(i + 1)
            switch arg {
            case let .text(s): sqlite3_bind_text(stmt, idx, s, -1, Self.transient)
            case let .textOrNull(s):
                if let s { sqlite3_bind_text(stmt, idx, s, -1, Self.transient) } else { sqlite3_bind_null(stmt, idx) }
            case let .int(v): sqlite3_bind_int64(stmt, idx, v)
            case let .real(v): sqlite3_bind_double(stmt, idx, v)
            }
        }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { row(stmt); continue }
            if rc != SQLITE_DONE { Log.history.error("step failed: \(String(cString: sqlite3_errmsg(self.db)), privacy: .public)") }
            done(rc == SQLITE_DONE)
            return
        }
    }
}

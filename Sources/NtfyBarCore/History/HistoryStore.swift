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
    public var matchingTopicIds: Set<UUID> = []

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

    public private(set) var damagedCopy: URL?

    public init(url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let wal = Self.sidecar(url, "-wal")
        do {
            if try Self.fileSize(url) ?? 0 == 0, try Self.fileSize(wal) ?? 0 > 0 {  // SQLite would delete that WAL
                throw DamagedFile(error: .open("no history beside a non-empty WAL"))
            }
            try open(url)
        } catch let damage as DamagedFile {
            do {
                damagedCopy = try Self.archive(url)
            } catch {
                if let db {
                    var persist: Int32 = 1
                    sqlite3_file_control(db, "main", SQLITE_FCNTL_PERSIST_WAL, &persist)
                }
                close()
                Log.history.error("could not copy damaged history: \(error.localizedDescription, privacy: .public)")
                throw damage.error
            }
            close()
            for file in [wal, Self.sidecar(url, "-shm"), url] {
                try Self.removeIfPresent(file)
            }
            do { try open(url) }
            catch let damage as DamagedFile { close(); throw damage.error }
            catch { close(); throw error }
        } catch {
            close()
            throw error
        }
    }

    private struct DamagedFile: Error {
        let error: HistoryError
    }

    private func open(_ url: URL) throws {
        let code = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        if code != SQLITE_OK {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            let error = HistoryError.open(msg)
            if code == SQLITE_CORRUPT || code == SQLITE_NOTADB { throw DamagedFile(error: error) }
            throw error
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        guard try inspect("PRAGMA quick_check(1)", column: 0) == ["ok"] else {
            throw DamagedFile(error: .sql("history did not pass SQLite quick_check"))
        }
        try exec("PRAGMA journal_mode=WAL", schema: false)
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
        let deletedColumns = try inspect("PRAGMA table_info(deleted)", column: 1, schema: true)
        if !deletedColumns.contains("replay") { try exec("ALTER TABLE deleted ADD COLUMN replay INTEGER NOT NULL DEFAULT 0") }
        let messageColumns = try inspect("PRAGMA table_info(messages)", column: 1, schema: true)
        if !messageColumns.contains("server") { try exec("ALTER TABLE messages ADD COLUMN server TEXT") }
        if !messageColumns.contains("waiting") { try exec("ALTER TABLE messages ADD COLUMN waiting INTEGER NOT NULL DEFAULT 0") }
        if !messageColumns.contains("sent") { try exec("ALTER TABLE messages ADD COLUMN sent INTEGER NOT NULL DEFAULT 0") }
        try exec("CREATE INDEX IF NOT EXISTS deleted_topic_time ON deleted(topic_id, time)")
        try exec("CREATE INDEX IF NOT EXISTS messages_topic_time ON messages(topic_id, time)")
        try exec("CREATE INDEX IF NOT EXISTS messages_time ON messages(time)")  // the bell's panel: every topic by time
    }

    private static func sidecar(_ url: URL, _ suffix: String) -> URL {
        URL(fileURLWithPath: url.path + suffix)
    }

    private static func fileSize(_ url: URL) throws -> Int64? {
        do {
            return (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private static func removeIfPresent(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {}
    }

    private static func archive(_ url: URL) throws -> URL {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        let folder = url.deletingLastPathComponent()
        let suffixes = ["", "-wal", "-shm"]
        var number = 0
        var dest: URL
        repeat {
            let extra = number == 0 ? "" : "-\(number)"
            dest = folder.appendingPathComponent("history.corrupt-\(stamp)\(extra).sqlite")
            number += 1
        } while suffixes.contains(where: { fm.fileExists(atPath: sidecar(dest, $0).path) })
        var copies: [URL] = []
        do {
            for suffix in suffixes {
                let source = sidecar(url, suffix)
                if try fileSize(source) == nil { continue }
                let copy = sidecar(dest, suffix)
                try fm.copyItem(at: source, to: copy)
                copies.append(copy)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
            }
            return copies.first ?? dest
        } catch {
            for copy in copies { try? fm.removeItem(at: copy) }
            throw error
        }
    }

    deinit { sqlite3_close(db) }

    // MARK: writes

    /// `.duplicate` when (topicId, id) is already stored; `.failed` on a database error.
    @discardableResult
    public func insert(_ m: Message) -> InsertResult { insert(m, waiting: false) }

    func insert(_ m: Message, waiting: Bool) -> InsertResult {
        let sql = """
            INSERT OR IGNORE INTO messages (topic_id, id, time, received_at, priority, title, message, json, catch_up, read, server, waiting, sent)
            SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13 WHERE NOT EXISTS (SELECT 1 FROM deleted WHERE topic_id = ?1 AND id = ?2)
            """
        let ok = run(sql, [.text(m.topicId.uuidString), .text(m.ntfy.id), .int(m.ntfy.time),
                           .real(m.receivedAt.timeIntervalSince1970), .int(Int64(m.priority)), .textOrNull(m.title),
                           .text(m.body), .text(m.raw), .int(m.isCatchUp ? 1 : 0), .int(m.read || m.sent ? 1 : 0),
                           .textOrNull(m.server), .int(waiting ? 1 : 0), .int(m.sent ? 1 : 0)])
        guard ok else { return .failed }
        return sqlite3_changes(db) == 1 ? .inserted : .duplicate
    }

    @discardableResult
    func setWaiting(_ m: Message, _ waiting: Bool) -> Bool {
        run("UPDATE messages SET waiting = ? WHERE topic_id = ? AND id = ?",
            [.int(waiting ? 1 : 0), .text(m.topicId.uuidString), .text(m.ntfy.id)])
    }

    func waitingMessages() -> [Message] {
        query("SELECT \(Self.columns) FROM messages WHERE waiting = 1 ORDER BY received_at, rowid", [])
    }

    /// Closes the database; every later call fails cleanly (tests use this to simulate a broken store).
    public func close() {
        sqlite3_close(db)
        db = nil
    }

    /// topicId nil = every topic; id nil = every message of the topic(s).
    public func markRead(topicId: UUID? = nil, id: String? = nil) {
        var sql = "UPDATE messages SET read = 1 WHERE read = 0 AND sent = 0"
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
        each("UPDATE messages SET read = 1 WHERE read = 0 AND sent = 0 AND \(clause) RETURNING rowid", args) { rows.append(sqlite3_column_int64($0, 0)) }
        return rows
    }

    public func markUnread(rows: [Int64]) {
        for start in stride(from: 0, to: rows.count, by: 5000) {  // far below SQLite's limit for one statement
            run("UPDATE messages SET read = 0 WHERE sent = 0 AND rowid IN (\(rows[start..<min(start + 5000, rows.count)].map(String.init).joined(separator: ",")))", [])
        }
    }

    public func markUnread(_ m: Message) {
        run("UPDATE messages SET read = 0 WHERE sent = 0 AND topic_id = ? AND id = ?", [.text(m.topicId.uuidString), .text(m.ntfy.id)])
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
            m.topic_id = ?1 AND m.waiting = 0 AND (m.time < ?2 OR m.rowid NOT IN (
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

    func pluginHistory(topic: TopicConfig, server: String?, before: Int64?, after: Int64?, trigger: Message?, limit: Int) -> [Message] {
        var clause = """
            topic_id = ? AND CASE WHEN json_valid(json) THEN json_extract(json, '$.topic') END = ?
            AND (server IS NULL OR server = ?)
            """
        var args: [SQLValue] = [.text(topic.id.uuidString), .text(topic.topic), .textOrNull(server)]
        if let trigger {
            clause += " AND received_at <= ?"  // the trigger itself is in the answer, as plugins expect
            args.append(.real(trigger.receivedAt.timeIntervalSince1970))
        }
        if let before {
            clause += " AND time < ?"
            args.append(.int(before))
        } else if let after {
            clause += " AND time > ?"
            args.append(.int(after))
            return query("""
                SELECT * FROM (SELECT \(Self.columns), time AS t, rowid AS r FROM messages WHERE \(clause)
                ORDER BY time ASC, rowid ASC LIMIT ?) ORDER BY t DESC, r DESC
                """, args + [.int(Int64(limit))])
        }
        return query("SELECT \(Self.columns) FROM messages WHERE \(clause) ORDER BY time DESC, rowid DESC LIMIT ?",
                     args + [.int(Int64(limit))])
    }

    /// Case-insensitive substring match on title, body and attachment name.
    public func search(_ text: String, topicId: UUID? = nil, limit: Int) -> [Message] {
        page(HistoryFilter(topicId: topicId, text: text), limit: limit)
    }

    /// One page of the messages `filter` lets through, by their own time. `before`: the last message of the page above.
    public func page(_ filter: HistoryFilter, before: Message? = nil, limit: Int) -> [Message] {
        let (clause, args) = Self.clause(filter, before: before)
        return query("SELECT \(Self.columns) FROM messages WHERE \(clause) ORDER BY time DESC, rowid DESC LIMIT \(max(0, limit))", args)
    }

    public func commandMessages(_ query: CLIMessageQuery) -> [Message] {
        guard !query.topicIDs.isEmpty else { return [] }
        let placeholders = query.topicIDs.map { _ in "?" }.joined(separator: ",")
        var conditions = ["topic_id IN (\(placeholders))"]
        var values: [SQLValue] = query.topicIDs.map { .text($0.uuidString) }
        if query.unreadOnly { conditions.append("read = 0") }
        if let since = query.since {
            conditions.append("time >= ?")
            values.append(.int(Int64(ceil(since.timeIntervalSince1970))))
        }
        values.append(.int(Int64(query.limit + 1)))
        let sql = "SELECT \(Self.columns) FROM messages WHERE \(conditions.joined(separator: " AND ")) ORDER BY time DESC, rowid DESC LIMIT ?"
        return self.query(sql, values)
    }

    public func unread() -> [UnreadCount] {
        var out: [UnreadCount] = []
        each("SELECT topic_id, priority, COUNT(*) FROM messages WHERE read = 0 AND sent = 0 GROUP BY topic_id, priority", []) { stmt in
            guard let text = sqlite3_column_text(stmt, 0), let topicId = UUID(uuidString: String(cString: text)) else { return }
            out.append(UnreadCount(topicId: topicId, priority: Int(sqlite3_column_int64(stmt, 1)), count: Int(sqlite3_column_int64(stmt, 2))))
        }
        return out
    }

    public func unreadCount(matching filter: HistoryFilter, olderThan: Message? = nil) -> Int {
        let (clause, args) = Self.clause(filter, before: olderThan)
        var count = 0
        each("SELECT COUNT(*) FROM messages WHERE read = 0 AND sent = 0 AND \(clause)", args) { count = Int(sqlite3_column_int64($0, 0)) }
        return count
    }

    private static func clause(_ filter: HistoryFilter, times: Range<Int64>? = nil, before: Message? = nil) -> (String, [SQLValue]) {
        var parts = ["1"], args: [SQLValue] = []
        if let topicId = filter.topicId { parts.append("topic_id = ?"); args.append(.text(topicId.uuidString)) } else if !filter.hidden.isEmpty {
            parts.append("topic_id NOT IN (\(filter.hidden.map { "'\($0.uuidString)'" }.joined(separator: ",")))")
        }
        if filter.unreadOnly { parts.append("read = 0 AND sent = 0") }
        if !filter.text.isEmpty {
            let pattern = "%" + filter.text.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
            var matches = [
                "title LIKE ? ESCAPE '\\'",
                "message LIKE ? ESCAPE '\\'",
                "(CASE WHEN json_valid(json) THEN json_extract(json, '$.attachment.name') END) LIKE ? ESCAPE '\\'"
            ]
            if !filter.matchingTopicIds.isEmpty {
                matches.append("topic_id IN (\(filter.matchingTopicIds.map { "'\($0.uuidString)'" }.joined(separator: ",")))")
            }
            parts.append("(\(matches.joined(separator: " OR ")))")
            args += [.text(pattern), .text(pattern), .text(pattern)]
        }
        if let times { parts.append("time >= ? AND time < ?"); args += [.int(times.lowerBound), .int(times.upperBound)] }
        if let before {
            parts.append("(time, rowid) < (?, (SELECT rowid FROM messages WHERE topic_id = ? AND id = ?))")
            args += [.int(before.ntfy.time), .text(before.topicId.uuidString), .text(before.ntfy.id)]
        }
        return (parts.joined(separator: " AND "), args)
    }

    public func unreadCount(topicId: UUID? = nil) -> Int {
        var sql = "SELECT COUNT(*) FROM messages WHERE read = 0 AND sent = 0"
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

    private static let columns = "topic_id, json, received_at, catch_up, read, server, sent"

    private func check(_ code: Int32, expected: Int32 = SQLITE_OK, schema: Bool) throws {
        guard code != expected else { return }
        let error = HistoryError.sql(String(cString: sqlite3_errmsg(db)))
        if code == SQLITE_CORRUPT || code == SQLITE_NOTADB || (schema && code == SQLITE_ERROR) {
            throw DamagedFile(error: error)
        }
        throw error
    }

    private func exec(_ sql: String, schema: Bool = true) throws {
        try check(sqlite3_exec(db, sql, nil, nil, nil), schema: schema)
    }

    private func inspect(_ sql: String, column: Int32, schema: Bool = false) throws -> [String] {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        try check(sqlite3_prepare_v2(db, sql, -1, &stmt, nil), schema: schema)
        var rows: [String] = []
        while true {
            let code = sqlite3_step(stmt)
            if code != SQLITE_ROW {
                try check(code, expected: SQLITE_DONE, schema: schema)
                return rows
            }
            if let value = sqlite3_column_text(stmt, column) { rows.append(String(cString: value)) }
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
                               sent: sqlite3_column_int(stmt, 6) != 0, raw: raw,
                               server: sqlite3_column_text(stmt, 5).map { String(cString: $0) }))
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

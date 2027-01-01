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
    public private(set) var stepsAvailable = false
    // The app offers Undo for the most recent bulk mark. Keep its exact step numbers.
    private var bulkReadSteps: [Int64: Int64] = [:]
    /// When `markRead(matching:)` last marked: a message that came later can have the row of a deleted one.
    private var bulkReadAt: Date?

    public struct Deleted: Sendable {
        public let message: Message
        public let steps: [NoticeStep]
    }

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
        openSteps()
    }

    private func openSteps() {
        // Failure here must not go through the damaged-history recovery path.
        stepsAvailable = transaction {
            run("""
                CREATE TABLE IF NOT EXISTS steps (
                  n INTEGER PRIMARY KEY AUTOINCREMENT, topic_id TEXT, id TEXT, at REAL,
                  what TEXT, who TEXT, code TEXT, name TEXT, until REAL)
                """, [])
                && run("SELECT n, topic_id, id, at, what, who, code, name, until FROM steps LIMIT 0", [])
                && run("CREATE INDEX IF NOT EXISTS steps_message ON steps(topic_id, id, n)", [])
                && run("""
                    CREATE TRIGGER IF NOT EXISTS steps_delete_message AFTER DELETE ON messages BEGIN
                      DELETE FROM steps WHERE topic_id = OLD.topic_id AND id = OLD.id;
                    END
                    """, [])
                && run("""
                    CREATE TRIGGER IF NOT EXISTS steps_limit AFTER INSERT ON steps BEGIN
                      DELETE FROM steps WHERE n = (
                        SELECT n FROM steps WHERE topic_id = NEW.topic_id AND id = NEW.id ORDER BY n LIMIT 1 OFFSET 1)
                      AND (SELECT count(*) FROM steps WHERE topic_id = NEW.topic_id AND id = NEW.id) > 50;
                    END
                    """, [])
        }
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
        stepsAvailable = false
        bulkReadSteps.removeAll()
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
        var recorded: [Int64: Int64] = [:]
        let markedAt = Date()
        let didMark = transaction {
            let sql = "UPDATE messages SET read = 1 WHERE read = 0 AND sent = 0 AND \(clause) RETURNING rowid"
            guard each(sql, args, row: { rows.append(sqlite3_column_int64($0, 0)) }) else { return false }
            if stepsAvailable, !rows.isEmpty {
                let at = SQLValue.real(markedAt.timeIntervalSince1970)
                let marked = rows.map(String.init).joined(separator: ",")
                // Record in one statement so an error cannot leave a partial set of steps.
                each("""
                    INSERT INTO steps (topic_id, id, at, what, who, code)
                    SELECT topic_id, id, ?, 'acted', 'you', 'read' FROM messages WHERE rowid IN (\(marked))
                    RETURNING (SELECT rowid FROM messages WHERE topic_id = steps.topic_id AND id = steps.id), n
                    """, [at]) { stmt in
                    recorded[sqlite3_column_int64(stmt, 0)] = sqlite3_column_int64(stmt, 1)
                }
            }
            return true
        }
        guard didMark else { return [] }
        if !rows.isEmpty { (bulkReadSteps, bulkReadAt) = (recorded, markedAt) }
        return rows
    }

    public func markUnread(rows: [Int64]) {
        guard !rows.isEmpty else { return }
        let changed = transaction {
            for start in stride(from: 0, to: rows.count, by: 5000) {  // far below SQLite's limit for one statement
                guard run("UPDATE messages SET read = 0 WHERE sent = 0 AND received_at <= ? AND rowid IN (\(rows[start..<min(start + 5000, rows.count)].map(String.init).joined(separator: ",")))",
                          [.real((bulkReadAt ?? .distantFuture).timeIntervalSince1970)]) else { return false }
            }
            let stepNumbers = rows.compactMap { bulkReadSteps[$0] }.map(String.init).joined(separator: ",")
            if stepsAvailable, !stepNumbers.isEmpty {
                run("""
                    DELETE FROM steps AS s WHERE s.n IN (\(stepNumbers)) AND s.n = (
                      SELECT n FROM steps WHERE topic_id = s.topic_id AND id = s.id ORDER BY n DESC LIMIT 1)
                    """, [])
            }
            return true
        }
        if changed { for row in rows { bulkReadSteps.removeValue(forKey: row) } }
    }

    public func markUnread(_ m: Message) {
        run("UPDATE messages SET read = 0 WHERE sent = 0 AND topic_id = ? AND id = ?", [.text(m.topicId.uuidString), .text(m.ntfy.id)])
    }

    /// Its id is kept until the topic's retention is over: a reconnect asks for the newest message again, and it must not come back.
    @discardableResult
    public func delete(_ m: Message) -> Deleted? {
        let key = Self.messageKey(m)
        var deleted: Deleted?
        var deletedRow = false
        let ok = transaction {
            if let stored = message(topicId: m.topicId, id: m.ntfy.id) {
                deleted = Deleted(message: stored, steps: steps(for: [stored])[stored.id] ?? [])
            }
            guard run("INSERT OR REPLACE INTO deleted (topic_id, id, time) VALUES (?, ?, ?)", key + [.int(m.ntfy.time)]),
                  run("DELETE FROM messages WHERE topic_id = ? AND id = ?", key) else { return false }
            deletedRow = sqlite3_changes(db) == 1
            return true
        }
        return ok && deletedRow ? deleted : nil
    }

    /// Undo of `delete`.
    public func restore(_ deleted: Deleted) {
        restore(deleted.message, steps: deleted.steps)
    }

    public func restore(_ m: Message) {
        restore(m, steps: [])
    }

    private func restore(_ m: Message, steps: [NoticeStep]) {
        var inserted = false
        let restored = transaction {
            guard run("DELETE FROM deleted WHERE topic_id = ? AND id = ?", Self.messageKey(m)) else { return false }
            let result = insert(m)  // .duplicate: an earlier Undo or another writer already put the message back
            inserted = result == .inserted
            return result != .failed
        }
        guard restored, inserted, stepsAvailable, !steps.isEmpty else { return }
        transaction { steps.allSatisfy { insertStep($0, topicId: m.topicId, id: m.ntfy.id) } }  // the message is back with or without them
    }

    private static let purgeSelection = """
        m.topic_id = ?1 AND m.waiting = 0 AND (m.time < ?2 OR m.rowid NOT IN (
          SELECT rowid FROM messages WHERE topic_id = ?1 ORDER BY time DESC, rowid DESC LIMIT ?3))
        """

    private static func purgeArgs(topicId: UUID, keep: Int, days: Int, now: Date) -> [SQLValue] {
        let cutoff = Int64(now.timeIntervalSince1970) - Int64(days) * 86_400
        return [.text(topicId.uuidString), .int(cutoff), .int(Int64(max(keep, 0)))]
    }

    /// Keeps the newest `keep` messages of the topic and drops anything older than `days`.
    public func purge(topicId: UUID, keep: Int, days: Int, now: Date = Date()) {
        let args = Self.purgeArgs(topicId: topicId, keep: keep, days: days, now: now)
        discard(where: Self.purgeSelection, args: args)
        run("DELETE FROM deleted WHERE topic_id = ?1 AND time < ?2 AND replay = 0", Array(args.prefix(2)))
    }

    public func purgeCount(topicId: UUID, keep: Int, days: Int, now: Date = Date()) -> Int? {
        var count: Int?
        let ok = each("SELECT count(*) FROM messages AS m WHERE \(Self.purgeSelection)",
                      Self.purgeArgs(topicId: topicId, keep: keep, days: days, now: now)) {
            count = Int(sqlite3_column_int64($0, 0))
        }
        return ok ? count : nil
    }

    /// topicId nil = everything.
    @discardableResult
    public func clear(topicId: UUID? = nil) -> Bool {
        if let topicId {
            return discard(where: "m.topic_id = ?1", args: [.text(topicId.uuidString)])
        }
        return discard(where: "1", args: [])
    }

    @discardableResult
    func removeTopic(_ topicId: UUID) -> Bool {
        let args: [SQLValue] = [.text(topicId.uuidString)]
        return transaction {
            run("DELETE FROM messages WHERE topic_id = ?1", args)
                && run("DELETE FROM deleted WHERE topic_id = ?1", args)
        }
    }

    @discardableResult
    private func discard(where selection: String, args: [SQLValue]) -> Bool {
        let newest = """
            MAX(COALESCE((SELECT MAX(time) FROM messages WHERE topic_id = m.topic_id), m.time),
                COALESCE((SELECT MAX(time) FROM deleted WHERE topic_id = m.topic_id), m.time))
            """
        let topic = args.isEmpty ? "1" : "m.topic_id = ?1"
        // Inclusive replay can still reach the most recent discarded rows.
        return transaction {
            run("""
                INSERT OR IGNORE INTO deleted (topic_id, id, time, replay)
                SELECT m.topic_id, m.id, m.time, 1 FROM messages AS m
                WHERE (\(selection)) AND m.time >= \(newest) - 60
                """, args)
                && run("DELETE FROM deleted AS m WHERE \(topic) AND m.replay = 1 AND m.time < \(newest) - 60", Array(args.prefix(1)))
                && run("DELETE FROM messages AS m WHERE \(selection)", args)
        }
    }

    @discardableResult
    private func transaction(_ changes: () -> Bool) -> Bool {
        guard run("BEGIN IMMEDIATE", []) else { return false }
        if changes(), run("COMMIT", []) { return true }
        run("ROLLBACK", [])
        return false
    }

    // MARK: message steps

    public func addStep(_ step: NoticeStep, topicId: UUID, id: String) {
        guard stepsAvailable else { return }
        insertStep(step, topicId: topicId, id: id)
    }

    @discardableResult
    private func insertStep(_ step: NoticeStep, topicId: UUID, id: String) -> Bool {
        run("""
            INSERT INTO steps (topic_id, id, at, what, who, code, name, until)
            SELECT topic_id, id, ?3, ?4, ?5, ?6, ?7, ?8 FROM messages WHERE topic_id = ?1 AND id = ?2
            """, [.text(topicId.uuidString), .text(id), .real(step.at.timeIntervalSince1970),
                   .text(step.what.rawValue), .text(step.who.rawValue), .textOrNull(step.code),
                   .textOrNull(step.name), step.until.map { .real($0.timeIntervalSince1970) } ?? .null])
    }

    public func steps(for messages: [Message]) -> [Message.ID: [NoticeStep]] {
        guard stepsAvailable else { return [:] }
        let keys = Dictionary(messages.map { ($0.id, Self.messageKey($0)) }, uniquingKeysWith: { first, _ in first }).values
        let args = Array(keys)
        var result: [Message.ID: [NoticeStep]] = [:]
        for start in stride(from: 0, to: args.count, by: 500) {
            let batch = args[start..<min(start + 500, args.count)]
            let pairs = Array(repeating: "(?, ?)", count: batch.count).joined(separator: ",")
            each("""
                WITH requested(topic_id, id) AS (VALUES \(pairs))
                SELECT s.topic_id, s.id, s.at, s.what, s.who, s.code, s.name, s.until
                FROM requested JOIN steps AS s USING (topic_id, id) ORDER BY s.n
                """, batch.flatMap { $0 }) { stmt in
                func string(_ column: Int32) -> String? { sqlite3_column_text(stmt, column).map { String(cString: $0) } }
                guard let topic = string(0), let id = string(1), let what = string(3), let who = string(4) else { return }
                let until = sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))
                result["\(topic)/\(id)", default: []].append(
                    NoticeStep(at: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                               what: .init(rawValue: what), who: .init(rawValue: who), code: string(5), name: string(6), until: until))
            }
        }
        return result
    }

    public func interruptOpen(now: Date = Date()) {
        guard stepsAvailable else { return }
        run("""
            INSERT INTO steps (topic_id, id, at, what, who, code)
            SELECT s.topic_id, s.id, ?, 'interrupted', 'app', 'quit'
            FROM messages AS m JOIN steps AS s ON s.n = (
              SELECT n FROM steps
              WHERE topic_id = m.topic_id AND id = m.id
                AND ((what = 'shown' AND code = 'popup') OR
                     what IN ('shownAgain', 'snoozed', 'timedOut', 'dismissed', 'closed', 'acted', 'notShown'))
              ORDER BY n DESC LIMIT 1)
            WHERE s.what IN ('shown', 'shownAgain', 'snoozed') AND NOT EXISTS (
              SELECT 1 FROM steps WHERE topic_id = s.topic_id AND id = s.id AND n > s.n AND what = 'interrupted')
            """, [.real(now.timeIntervalSince1970)])
    }

    private static func messageKey(_ message: Message) -> [SQLValue] {
        [.text(message.topicId.uuidString), .text(message.ntfy.id)]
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
        case text(String), textOrNull(String?), int(Int64), real(Double), null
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
        each(sql, args) { _ in }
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

    @discardableResult
    private func each(_ sql: String, _ args: [SQLValue], row: (OpaquePointer) -> Void) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            Log.history.error("prepare failed: \(String(cString: sqlite3_errmsg(self.db)), privacy: .public)")
            return false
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
            case .null: sqlite3_bind_null(stmt, idx)
            }
        }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { row(stmt); continue }
            if rc != SQLITE_DONE { Log.history.error("step failed: \(String(cString: sqlite3_errmsg(self.db)), privacy: .public)") }
            return rc == SQLITE_DONE
        }
    }
}

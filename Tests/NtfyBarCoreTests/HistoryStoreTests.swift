import Foundation
import SQLite3
import Testing
@testable import NtfyBarCore

@Suite("HistoryStore")
@MainActor
struct HistoryStoreTests {
    let dir = tempDir()
    let a = UUID()
    let b = UUID()

    func store() throws -> HistoryStore { try HistoryStore(url: dir.appendingPathComponent("history.sqlite")) }

    @Test func attachmentSearchSharesPageCountAndMarkRead() throws {
        let h = try store()
        var m = makeMessage(topicId: a, id: "photo")
        m.ntfy.attachment = NtfyAttachment(name: "photo_1.jpg")
        m.raw = String(decoding: try JSONEncoder().encode(m.ntfy), as: UTF8.self)
        h.insert(m)
        var bad = makeMessage(topicId: a, id: "broken")
        bad.raw = "{"
        h.insert(bad)
        h.insert(makeMessage(topicId: b, id: "elsewhere", title: "photoX1"))
        let filter = HistoryFilter(text: "PHOTO_1")
        #expect(h.page(filter, limit: 10).map(\.ntfy.id) == ["photo"])
        #expect(h.unreadCount(matching: filter) == 1)
        #expect(h.markRead(matching: filter).count == 1)
        #expect(h.unreadCount(matching: filter) == 0)
    }

    @Test(arguments: [false, true])
    func oldHistoryAndOldInsertRoundTripWithSentRows(oldFile: Bool) throws {
        let url = dir.appendingPathComponent("history.sqlite")
        func legacy(_ id: String, create: Bool = false) throws {
            var db: OpaquePointer?
            try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
            defer { sqlite3_close(db) }
            if create {
                try #require(sqlite3_exec(db, """
                    CREATE TABLE messages (topic_id TEXT NOT NULL, id TEXT NOT NULL, time INTEGER NOT NULL,
                    received_at REAL NOT NULL, priority INTEGER NOT NULL, title TEXT, message TEXT, json TEXT NOT NULL,
                    catch_up INTEGER NOT NULL DEFAULT 0, read INTEGER NOT NULL DEFAULT 0, server TEXT,
                    waiting INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (topic_id, id))
                    """, nil, nil, nil) == SQLITE_OK)
                try #require(sqlite3_exec(db, """
                    CREATE TABLE deleted (topic_id TEXT NOT NULL, id TEXT NOT NULL, time INTEGER NOT NULL,
                    replay INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (topic_id, id))
                    """, nil, nil, nil) == SQLITE_OK)
            }
            let m = makeMessage(topicId: a, id: id)
            try #require(sqlite3_exec(db, """
                INSERT OR IGNORE INTO messages
                (topic_id,id,time,received_at,priority,title,message,json,catch_up,read,server,waiting)
                SELECT '\(a.uuidString)', '\(id)', 1, 1, 3, NULL, '', '\(m.raw)', 0, 0, NULL, 0
                WHERE NOT EXISTS (SELECT 1 FROM deleted WHERE topic_id = '\(a.uuidString)' AND id = '\(id)')
                """, nil, nil, nil) == SQLITE_OK)
        }
        if oldFile { try legacy("old-file", create: true) }
        let h = try store()
        if oldFile { #expect(h.message(topicId: a, id: "old-file")?.sent == false) }
        var sent = makeMessage(topicId: a, id: "sent")
        sent.sent = true
        #expect(h.insert(sent) == .inserted)
        let saved = try #require(h.message(topicId: a, id: "sent"))
        #expect(saved.sent && saved.read)
        h.markUnread(saved)
        h.markUnread(rows: [1, 2])
        h.markRead(topicId: a, id: "sent")
        #expect(h.message(topicId: a, id: "sent")?.read == true)
        h.delete(saved)
        h.restore(saved)
        h.close()
        try legacy("old-insert")
        let reopened = try store()
        #expect(reopened.message(topicId: a, id: "old-insert")?.sent == false)
        #expect(reopened.message(topicId: a, id: "sent")?.sent == true)
        #expect(reopened.unreadCount() == (oldFile ? 2 : 1))
    }

    @Test func insertDedupesOnTopicAndId() throws {
        let h = try store()
        let m = makeMessage(topicId: a, id: "x1")
        #expect(h.insert(m) == .inserted)
        #expect(h.insert(m) == .duplicate, "same (topicId, id) again")
        #expect(h.insert(makeMessage(topicId: b, id: "x1")) == .inserted, "same id on another topic is a different message")
        #expect(h.count() == 2)
    }

    @Test func fileIsMode600() throws {
        _ = try store()
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("history.sqlite").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func roundTripsMessageFields() throws {
        let h = try store()
        let m = makeMessage(topicId: a, id: "r1", time: 1234, title: "Title", body: "Body", priority: 5, tags: ["warning"],
                            click: "https://example.com", isCatchUp: true)
        h.insert(m)
        let got = try #require(h.recent(topicId: a, limit: 1).first)
        #expect(got.ntfy == m.ntfy)
        #expect(got.isCatchUp)
        #expect(!got.read)
        #expect(got.raw == m.raw)
    }

    @Test func pagingOlderAndNewer() throws {
        let h = try store()
        for t in Int64(1)...10 { h.insert(makeMessage(topicId: a, id: "m\(t)", time: t)) }
        h.insert(makeMessage(topicId: b, id: "other", time: 5))
        #expect(h.recent(topicId: a, limit: 3).map(\.ntfy.time) == [10, 9, 8])
        #expect(h.older(topicId: a, before: 8, limit: 3).map(\.ntfy.time) == [7, 6, 5])
        #expect(h.newer(topicId: a, after: 3, limit: 2).map(\.ntfy.time) == [5, 4], "the 2 right after 3, newest first")
        #expect(h.older(topicId: a, before: 1, limit: 5).isEmpty)
        #expect(h.recent(limit: 100).count == 11)
    }

    @Test func searchMatchesTitleAndBodyAndEscapesWildcards() throws {
        let h = try store()
        h.insert(makeMessage(topicId: a, id: "1", title: "Disk FULL", body: "x"))
        h.insert(makeMessage(topicId: a, id: "2", title: "ok", body: "backup done 100%"))
        h.insert(makeMessage(topicId: b, id: "3", title: "disk", body: "y"))
        #expect(Set(h.search("disk", limit: 10).map(\.ntfy.id)) == ["1", "3"])
        #expect(h.search("disk", topicId: a, limit: 10).map(\.ntfy.id) == ["1"])
        #expect(h.search("100%", limit: 10).map(\.ntfy.id) == ["2"])
        #expect(h.search("%", limit: 10).map(\.ntfy.id) == ["2"], "% is literal")
        #expect(h.search("_", limit: 10).isEmpty, "_ is literal")
        h.insert(makeMessage(topicId: a, id: "4", title: "it's O'Brien", body: "z"))
        #expect(h.search("'", limit: 10).map(\.ntfy.id) == ["4"], "quotes are bound, not spliced")
    }

    @Test func unreadAndMarkRead() throws {
        let h = try store()
        h.insert(makeMessage(topicId: a, id: "1"))
        h.insert(makeMessage(topicId: a, id: "2"))
        h.insert(makeMessage(topicId: b, id: "3"))
        #expect(h.unreadCount() == 3)
        h.markRead(topicId: a, id: "1")
        #expect(h.unreadCount() == 2)
        #expect(h.unreadCount(topicId: a) == 1)
        h.markRead(topicId: b)
        #expect(h.unreadCount() == 1)
        h.markRead()
        #expect(h.unreadCount() == 0)
    }

    @Test func purgeByCountAndAge() throws {
        let h = try store()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let day: Int64 = 86_400
        for i in Int64(0)..<10 { h.insert(makeMessage(topicId: a, id: "n\(i)", time: 1_700_000_000 - i * 60)) }
        h.insert(makeMessage(topicId: a, id: "old", time: 1_700_000_000 - 40 * day))
        h.insert(makeMessage(topicId: b, id: "keep", time: 1_700_000_000 - 40 * day))
        h.purge(topicId: a, keep: 5, days: 30, now: now)
        #expect(h.count(topicId: a) == 5)
        #expect(h.recent(topicId: a, limit: 10).map(\.ntfy.id) == ["n0", "n1", "n2", "n3", "n4"])
        #expect(h.count(topicId: b) == 1, "other topics untouched")
        h.purge(topicId: a, keep: 100, days: 30, now: now.addingTimeInterval(Double(30 * day) + 1))
        #expect(h.count(topicId: a) == 0, "all older than 30 days now")
    }

    @Test func clearTopicOrAll() throws {
        let h = try store()
        h.insert(makeMessage(topicId: a, id: "1"))
        h.insert(makeMessage(topicId: b, id: "2"))
        h.clear(topicId: a)
        #expect(h.count() == 1)
        h.clear()
        #expect(h.count() == 0)
    }

    @Test func discardedIDsExpireOutsideTheReplayWindow() throws {
        let h = try store()
        let oldest = makeMessage(topicId: a, id: "oldest", time: 40)
        let edge = makeMessage(topicId: a, id: "edge", time: 41)
        let newest = makeMessage(topicId: a, id: "newest", time: 101)
        for m in [oldest, edge, newest] { h.insert(m) }
        h.clear(topicId: a)
        #expect(h.insert(oldest) == .inserted)
        #expect(h.insert(edge) == .duplicate)
        #expect(h.insert(newest) == .duplicate)
        h.removeTopic(a)
        #expect(h.count() == 0)
        #expect(h.insert(edge) == .inserted)
        #expect(h.insert(newest) == .inserted)
    }

    @Test func closedStoreFailsCleanly() throws {
        let h = try store()
        h.close()
        #expect(h.insert(makeMessage(topicId: a, id: "z")) == .failed)
        #expect(h.recent(limit: 5).isEmpty)
        #expect(h.unreadCount() == 0)
    }

    @Test func persistsAcrossReopen() throws {
        do {
            let h = try store()
            h.insert(makeMessage(topicId: a, id: "p"))
        }
        let h2 = try store()
        #expect(h2.count() == 1)
        #expect(h2.insert(makeMessage(topicId: a, id: "p")) == .duplicate)
    }

    @Test func filterByTopicUnreadAndText() throws {
        let h = try store()
        h.insert(makeMessage(topicId: a, id: "1", time: 1, title: "Disk full"))
        h.insert(makeMessage(topicId: a, id: "2", time: 2, title: "Door", body: "disk is fine"))
        h.insert(makeMessage(topicId: b, id: "3", time: 3, title: "Disk 100%"))
        h.markRead(topicId: a, id: "1")
        func ids(_ f: HistoryFilter) -> [String] { h.page(f, limit: 9).map(\.ntfy.id) }
        #expect(ids(HistoryFilter()) == ["3", "2", "1"], "newest first")
        #expect(ids(HistoryFilter(topicId: a)) == ["2", "1"])
        #expect(ids(HistoryFilter(unreadOnly: true)) == ["3", "2"])
        #expect(ids(HistoryFilter(text: "DISK")) == ["3", "2", "1"])
        #expect(ids(HistoryFilter(text: "0%")) == ["3"], "% is a character, not a wildcard")
        #expect(ids(HistoryFilter(topicId: a, unreadOnly: true, text: "disk")) == ["2"])
        #expect(ids(HistoryFilter(topicId: UUID())).isEmpty)
    }

    /// Several messages in one second, and a page border inside it: none twice, none missing.
    @Test func pagesCoverEverythingOnce() throws {
        let h = try store()
        for i in 0..<230 { h.insert(makeMessage(topicId: i % 3 == 0 ? a : b, id: "m\(i)", time: Int64(i / 7))) }
        for filter in [HistoryFilter(), HistoryFilter(topicId: b), HistoryFilter(text: "hello")] {
            var all: [Message] = [], page = h.page(filter, limit: 50)
            while !page.isEmpty {
                all += page
                page = h.page(filter, before: all.last, limit: 50)
            }
            #expect(all.map(\.id) == h.page(filter, limit: 1000).map(\.id))
            #expect(Set(all.map(\.id)).count == all.count)
            #expect(all.map(\.ntfy.time) == all.map(\.ntfy.time).sorted(by: >))
        }
    }

    /// Someone cleared or purged the message the next page hangs on.
    @Test func nextPageAfterItsMessageIsGone() throws {
        let h = try store()
        for t in Int64(1)...5 { h.insert(makeMessage(topicId: a, id: "m\(t)", time: t)) }
        let last = try #require(h.page(HistoryFilter(), limit: 2).last)
        h.purge(topicId: a, keep: 1, days: 36_500)
        for t in Int64(1)...3 { h.insert(makeMessage(topicId: a, id: "new\(t)", time: t)) }
        #expect(h.page(HistoryFilter(), before: last, limit: 9).map(\.ntfy.time) == [3, 2, 1])
    }

    @Test func unreadCountsByTopicAndPriority() throws {
        let h = try store()
        h.insert(makeMessage(topicId: a, id: "1", priority: 5))
        h.insert(makeMessage(topicId: a, id: "2", priority: 5))
        h.insert(makeMessage(topicId: a, id: "3"))
        h.insert(makeMessage(topicId: b, id: "4", priority: 4))
        h.insert(makeMessage(topicId: b, id: "5", priority: 4))
        h.markRead(topicId: b, id: "5")
        let unread = h.unread()
        #expect(unread.count == 3)
        #expect(unread.contains(UnreadCount(topicId: a, priority: 5, count: 2)))
        #expect(unread.contains(UnreadCount(topicId: b, priority: 4, count: 1)))
        #expect(unread.reduce(0) { $0 + $1.count } == h.unreadCount())
    }

    /// Mark All Read in the bell's panel: only what its filter shows.
    @Test func markReadMatchingAFilter() throws {
        let h = try store()
        h.insert(makeMessage(topicId: a, id: "1", title: "Disk"))
        h.insert(makeMessage(topicId: a, id: "2", title: "Door"))
        h.insert(makeMessage(topicId: b, id: "3", title: "Disk"))
        h.markRead(matching: HistoryFilter(topicId: a, text: "disk"))
        #expect(Set(h.page(HistoryFilter(unreadOnly: true), limit: 9).map(\.ntfy.id)) == ["2", "3"])
        h.markRead(matching: HistoryFilter())
        #expect(h.unreadCount() == 0)
    }

    /// Undo makes unread exactly what the bulk mark took, not what was read before.
    @Test func bulkMarkAndUndoWithEachFilter() throws {
        let filters: [(HistoryFilter, Set<String>)] = [
            (HistoryFilter(), ["1", "2", "3"]), (HistoryFilter(topicId: a), ["1", "2"]), (HistoryFilter(unreadOnly: true), ["1", "2", "3"]),
            (HistoryFilter(text: "disk"), ["1", "3"]), (HistoryFilter(topicId: a, unreadOnly: true, text: "disk"), ["1"]),
        ]
        let h = try store()
        h.insert(makeMessage(topicId: a, id: "1", time: 100, title: "Disk"))
        h.insert(makeMessage(topicId: a, id: "2", time: 200, title: "Door"))
        h.insert(makeMessage(topicId: b, id: "3", time: 300, title: "Disk"))
        h.insert(makeMessage(topicId: a, id: "read", time: 400, title: "Disk"))
        h.markRead(topicId: a, id: "read")
        func unread() -> Set<String> { Set(h.page(HistoryFilter(unreadOnly: true), limit: 9).map(\.ntfy.id)) }
        for (filter, marked) in filters {
            #expect(h.unreadCount(matching: filter) == marked.count)
            let rows = h.markRead(matching: filter)
            #expect(unread() == Set(["1", "2", "3"]).subtracting(marked))
            h.markUnread(rows: rows)
            #expect(unread() == ["1", "2", "3"])
        }
        #expect(h.markRead(matching: HistoryFilter(), times: 100..<200).count == 1, "a day: from its start to the next one")
        #expect(unread() == ["2", "3"])
        let third = try #require(h.message(topicId: b, id: "3"))
        #expect(h.unreadCount(matching: HistoryFilter(), olderThan: third) == 1)
        h.markRead(matching: HistoryFilter(), olderThan: third)
        #expect(unread() == ["3"], "older ones only, not the message itself")
    }

    @Test func undoOfThousands() throws {
        let h = try store()
        for i in 0..<6000 { h.insert(makeMessage(topicId: a, id: "\(i)", time: Int64(i))) }
        let rows = h.markRead(matching: HistoryFilter())
        #expect(h.unreadCount() == 0)
        h.markUnread(rows: rows)
        #expect(h.unreadCount() == 6000)
    }

    @Test func hiddenTopicsAreLeftOutUnlessChosen() throws {
        let h = try store()
        h.insert(makeMessage(topicId: a, id: "1"))
        h.insert(makeMessage(topicId: b, id: "2"))
        var filter = HistoryFilter()
        filter.hidden = [b]
        #expect(h.page(filter, limit: 9).map(\.ntfy.id) == ["1"])
        #expect(h.markRead(matching: filter).count == 1)
        #expect(h.unreadCount(topicId: b) == 1, "Mark All Read leaves a hidden topic alone")
    }

    /// The server sends the newest message again after a reconnect.
    @Test func deletedStaysDeletedAndUndoBringsItBack() throws {
        let h = try store()
        let m = makeMessage(topicId: a, id: "1", time: 1000)
        h.insert(m)
        h.markRead(topicId: a, id: "1")
        let read = try #require(h.message(topicId: a, id: "1"))
        h.delete(read)
        #expect(h.count() == 0)
        #expect(h.insert(m) == .duplicate)
        h.restore(read)
        #expect(h.message(topicId: a, id: "1")?.read == true, "as it was")
        h.delete(read)
        h.purge(topicId: a, keep: 10, days: 1, now: Date(timeIntervalSince1970: 1000 + 3 * 86_400))
        #expect(h.insert(m) == .inserted, "forgotten after the topic's retention")
    }

    @Test func markOneUnread() throws {
        let h = try store()
        let m = makeMessage(topicId: a, id: "1")
        h.insert(m)
        h.markRead(topicId: a, id: "1")
        h.markUnread(m)
        #expect(h.unreadCount() == 1)
    }
}

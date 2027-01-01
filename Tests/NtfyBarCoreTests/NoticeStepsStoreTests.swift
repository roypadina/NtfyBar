import Foundation
import SQLite3
import Testing
@testable import NtfyBarCore

@Suite("Message steps in SQLite")
@MainActor
struct NoticeStepsStoreTests {
    let url = tempDir().appendingPathComponent("history.sqlite")
    let topic = UUID()
    let otherTopic = UUID()
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let popup = NoticeStep(at: Date(timeIntervalSince1970: 12), what: .shown, who: .app, code: "popup")

    private func sql(_ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
        let result = sqlite3_exec(db, sql, nil, nil, nil)
        try #require(result == SQLITE_OK, Comment(rawValue: String(cString: sqlite3_errmsg(db))))
    }

    private func record(_ step: NoticeStep, for message: Message, in store: HistoryStore) {
        store.addStep(step, topicId: message.topicId, id: message.ntfy.id)
    }

    @Test func oldSchemaOpensTwiceAndRawDeleteCleansUp() throws {
        try sql("""
            CREATE TABLE messages (
                topic_id TEXT NOT NULL, id TEXT NOT NULL, time INTEGER NOT NULL, received_at REAL NOT NULL,
                priority INTEGER NOT NULL, title TEXT, message TEXT, json TEXT NOT NULL, catch_up INTEGER NOT NULL DEFAULT 0,
                read INTEGER NOT NULL DEFAULT 0, server TEXT, waiting INTEGER NOT NULL DEFAULT 0,
                sent INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (topic_id, id));
            CREATE TABLE deleted (
                topic_id TEXT NOT NULL, id TEXT NOT NULL, time INTEGER NOT NULL, replay INTEGER NOT NULL DEFAULT 0,
                PRIMARY KEY (topic_id, id));
            """)
        let message = makeMessage(topicId: topic, id: "same")
        let other = makeMessage(topicId: otherTopic, id: "same")
        let store = try HistoryStore(url: url)
        #expect(store.stepsAvailable)
        #expect(store.damagedCopy == nil)
        store.insert(message)
        store.insert(other)
        record(popup, for: message, in: store)
        record(popup, for: other, in: store)
        store.close()

        let reopened = try HistoryStore(url: url)
        #expect(reopened.stepsAvailable)
        #expect(reopened.steps(for: [message, other]) == [message.id: [popup], other.id: [popup]])
        try sql("DELETE FROM messages WHERE topic_id = '\(topic.uuidString)' AND id = 'same'")
        #expect(reopened.steps(for: [message, other]) == [other.id: [popup]])
    }

    @Test func viewLeavesMessageStorageWorkingAndHistoryUndamaged() throws {
        try sql("CREATE VIEW steps AS SELECT 1 AS n")
        let store = try HistoryStore(url: url)
        let message = makeMessage(topicId: topic, receivedAt: now)
        #expect(!store.stepsAvailable)
        #expect(store.damagedCopy == nil)
        #expect(store.insert(message) == .inserted)
        record(popup, for: message, in: store)
        store.interruptOpen(now: now)
        #expect(store.steps(for: [message]).isEmpty)
        let rows = store.markRead(matching: HistoryFilter())
        #expect(rows.count == 1)
        #expect(store.unreadCount() == 0)
        store.markUnread(rows: rows)
        #expect(store.unreadCount() == 1)
        let deleted = try #require(store.delete(message))
        #expect(deleted.steps.isEmpty)
        store.restore(deleted)
        #expect(store.message(topicId: topic, id: message.ntfy.id) == message)
    }

    @Test func deleteAndRestoreUseTheStoredReadFlagAndTimelineAcrossClear() throws {
        let store = try HistoryStore(url: url)
        let message = makeMessage(topicId: topic, id: "one")
        let missing = makeMessage(topicId: topic, id: "missing")
        let unusual = NoticeStep(at: now, what: .init(rawValue: "future"), who: .init(rawValue: "visitor"),
                                 code: "", name: "A title", until: now.addingTimeInterval(4))
        record(popup, for: missing, in: store)
        #expect(store.steps(for: [missing]).isEmpty)
        #expect(store.delete(missing) == nil)
        #expect(store.insert(missing) == .duplicate)
        store.insert(message)
        record(popup, for: message, in: store)
        record(unusual, for: message, in: store)
        store.markRead(topicId: topic, id: "one")
        let deleted = try #require(store.delete(message))
        #expect(deleted.message.read)
        #expect(deleted.steps == [popup, unusual])
        #expect(store.insert(message) == .duplicate)
        #expect(store.steps(for: [message]).isEmpty)
        let stillThere = makeMessage(topicId: topic, id: "two")
        store.insert(stillThere)
        record(popup, for: stillThere, in: store)
        #expect(store.clear())
        #expect(store.steps(for: [stillThere]).isEmpty)
        store.restore(deleted)
        store.restore(deleted)
        #expect(store.message(topicId: topic, id: "one") == deleted.message)
        #expect(store.steps(for: [message])[message.id] == [popup, unusual])
    }

    @Test func failedDeleteRollsBackItsTombstoneAndFailedStepsStillRestoreTheMessage() throws {
        let store = try HistoryStore(url: url)
        let message = makeMessage(topicId: topic, id: "one")
        store.insert(message)
        record(popup, for: message, in: store)
        try sql("CREATE TRIGGER stop_delete BEFORE DELETE ON messages BEGIN SELECT RAISE(ABORT, 'test'); END")
        #expect(store.delete(message) == nil)
        #expect(store.steps(for: [message])[message.id] == [popup])
        try sql("DROP TRIGGER stop_delete; DELETE FROM messages")
        #expect(store.insert(message) == .inserted)
        record(popup, for: message, in: store)
        let deletion = try #require(store.delete(message))
        try sql("CREATE TRIGGER stop_restore BEFORE INSERT ON steps BEGIN SELECT RAISE(ABORT, 'test'); END")
        store.restore(deletion)
        #expect(store.message(topicId: topic, id: "one") == deletion.message)
        #expect(store.steps(for: [message]).isEmpty)
    }

    @Test func undoOfABulkReadLeavesALaterMessageInAFreedRow() throws {
        let store = try HistoryStore(url: url)
        store.insert(makeMessage(topicId: topic, id: "old", receivedAt: Date().addingTimeInterval(-60)))
        let rows = store.markRead(matching: HistoryFilter())
        #expect(rows.count == 1)
        store.purge(topicId: topic, keep: 0, days: 1)
        let later = makeMessage(topicId: topic, id: "new", receivedAt: Date().addingTimeInterval(1))
        store.insert(later)
        store.markRead(topicId: topic, id: "new")
        store.markUnread(rows: rows)
        #expect(store.unreadCount() == 0)
    }

    @Test func bulkReadAndUndoOnlyRemoveTheirNewestReadStep() throws {
        let store = try HistoryStore(url: url)
        let messages = (1...4).map { makeMessage(topicId: $0 == 4 ? otherTopic : topic, id: "m\($0)") }
        for message in messages {
            store.insert(message)
            record(popup, for: message, in: store)
        }
        store.markRead(topicId: topic, id: "m3")
        let rows = store.markRead(matching: HistoryFilter(topicId: topic))
        #expect(rows.count == 2)
        let before = store.steps(for: messages)
        for message in messages.prefix(2) {
            #expect(before[message.id]?.map(\.what) == [.shown, .acted])
            #expect(before[message.id]?.last?.who == .you)
            #expect(before[message.id]?.last?.code == "read")
        }
        #expect(before[messages[2].id] == [popup])
        #expect(before[messages[3].id] == [popup])

        // An individual Read after the bulk mark has the same code and must survive Undo.
        let later = NoticeStep(at: now, what: .acted, who: .you, code: "read")
        store.markUnread(messages[1])
        store.markRead(topicId: topic, id: "m2")
        record(later, for: messages[1], in: store)
        store.markUnread(rows: rows)
        #expect(store.unreadCount() == 3)
        let after = store.steps(for: messages)
        #expect(after[messages[0].id] == [popup])
        #expect(after[messages[1].id] == (before[messages[1].id] ?? []) + [later])
    }

    @Test func bulkReadStillMarksWhenStepRecordingFails() throws {
        let store = try HistoryStore(url: url)
        let message = makeMessage(topicId: topic)
        store.insert(message)
        try sql("CREATE TRIGGER stop_recording BEFORE INSERT ON steps BEGIN SELECT RAISE(ABORT, 'test'); END")
        let rows = store.markRead(matching: HistoryFilter())
        #expect(rows.count == 1)
        #expect(store.unreadCount() == 0)
        store.markUnread(rows: rows)
        #expect(store.unreadCount() == 1)
    }

    @Test func stepLimitKeepsFirstAndBatchedReadsCoverEveryMessageExactlyOnce() throws {
        let store = try HistoryStore(url: url)
        let messages = (0...500).map { makeMessage(topicId: $0.isMultiple(of: 2) ? topic : otherTopic, id: "m\($0)") }
        let first = try #require(messages.first)
        for message in messages {
            store.insert(message)
            record(popup, for: message, in: store)
        }
        for i in 1...55 {
            record(NoticeStep(at: now.addingTimeInterval(-Double(i)), what: .joined, who: .app, code: String(i)), for: first, in: store)
        }
        let got = store.steps(for: messages + [first])
        #expect(got.count == 501)
        #expect(got[first.id]?.count == 50)
        #expect(got[first.id]?.first == popup)
        #expect(got[first.id]?.dropFirst().compactMap(\.code) == (7...55).map(String.init))
        #expect(messages.dropFirst().allSatisfy { got[$0.id] == [popup] })
    }

    @Test func purgeCountSharesTheCutoffAndKeepOrderAndExcludesWaitingRows() throws {
        let store = try HistoryStore(url: url)
        let t = Int64(now.timeIntervalSince1970)
        let old = makeMessage(topicId: topic, id: "old", time: t - 3 * 86_400)
        let waiting = makeMessage(topicId: topic, id: "waiting", time: t - 4 * 86_400)
        let cutoff = makeMessage(topicId: topic, id: "cutoff", time: t - 2 * 86_400)
        let one = makeMessage(topicId: topic, id: "one", time: t)
        let two = makeMessage(topicId: topic, id: "two", time: t)
        store.insert(waiting, waiting: true)
        for message in [old, cutoff, one, two] {
            store.insert(message)
            record(popup, for: message, in: store)
        }
        store.insert(makeMessage(topicId: otherTopic, time: t - 3 * 86_400))
        #expect(store.purgeCount(topicId: topic, keep: 10, days: 2, now: now) == 1)
        let before = store.count(topicId: topic)
        let preview = store.purgeCount(topicId: topic, keep: 1, days: 2, now: now)
        store.purge(topicId: topic, keep: 1, days: 2, now: now)
        #expect(preview == 3 && preview == before - store.count(topicId: topic))
        #expect(store.steps(for: [old, cutoff, one, two]) == [two.id: [popup]])
        #expect(store.message(topicId: topic, id: "waiting") != nil)
        #expect(store.count(topicId: otherTopic) == 1)
        store.close()
        #expect(store.purgeCount(topicId: topic, keep: 1, days: 2, now: now) == nil)
    }

    @Test func interruptOpenUsesTheLatestRelevantStepAndRunsOnlyOnce() throws {
        let store = try HistoryStore(url: url)
        func step(_ what: NoticeStep.What, _ code: String? = nil) -> NoticeStep {
            NoticeStep(at: now, what: what, who: .app, code: code)
        }
        let quit = step(.interrupted, "quit")
        let joined = step(.joined)
        let cases: [([NoticeStep], Bool)] = [
            ([popup], true), ([step(.shown, "banner")], false), ([step(.shownAgain)], true),
            ([step(.snoozed)], true), ([popup, step(.shown, "banner"), joined], true),
            ([popup, step(.timedOut)], false), ([popup, step(.dismissed)], false),
            ([popup, step(.closed)], false), ([popup, step(.acted)], false),
            ([popup, step(.notShown)], false), ([popup, quit, joined], false),
            ([popup, quit, step(.shownAgain)], true), ([joined], false), ([], false)
        ]
        let messages = cases.indices.map { makeMessage(topicId: topic, id: "m\($0)") }
        for (message, (steps, _)) in zip(messages, cases) {
            store.insert(message)
            for step in steps { record(step, for: message, in: store) }
        }
        store.interruptOpen(now: now)
        store.interruptOpen(now: now.addingTimeInterval(1))
        let all = store.steps(for: messages)
        for (message, (steps, interrupted)) in zip(messages, cases) {
            #expect(all[message.id, default: []] == steps + (interrupted ? [quit] : []), Comment(rawValue: message.id))
        }
    }
}

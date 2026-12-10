import Foundation
import SmithCore
@testable import CobbleMessages
import SQLite3
import Testing

/// `--expect-latest` must agree with `thread` about what "newer than the anchor" means.
@Suite("Messages --expect-latest ordering")
struct MessagesExpectLatestOrderingTests {
    private static let chat = "iMessage;-;+15550100101"

    /// Rows are inserted out of date order on purpose: ROWID order and Message date order disagree.
    private static func store() throws -> (SQLiteChatStore, URL) {
        let database = try FixtureSQLiteChatDB("""
        CREATE TABLE chat (guid TEXT);
        CREATE TABLE handle (id TEXT);
        CREATE TABLE message (guid TEXT, date INTEGER, text TEXT, handle_id INTEGER, is_from_me INTEGER,
                              item_type INTEGER DEFAULT 0, is_system_message INTEGER DEFAULT 0,
                              associated_message_type INTEGER DEFAULT 0, date_edited INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER);
        INSERT INTO chat VALUES ('\(chat)'), ('iMessage;-;+15550100102');
        INSERT INTO handle VALUES ('+15550100101');
        INSERT INTO message (guid, date, text, handle_id, is_from_me, item_type, associated_message_type, date_edited)
        VALUES
          ('tie-low', 2000, 'Same time, stored first', 1, 0, 0, 0, 0),
          ('newer-low', 3000, 'Newer but stored early', 1, 0, 0, 0, 0),
          ('anchor', 2000, 'What the caller read', 1, 0, 0, 0, 0),
          ('older-high', 1000, 'Older but stored late', 1, 0, 0, 0, 0),
          ('tie-high', 2000, 'Same time, stored after', 1, 0, 0, 0, 0),
          ('mine', 2500, 'My own reply', 0, 1, 0, 0, 0),
          ('tapback', 4000, 'Loved a message', 1, 0, 0, 2000, 0),
          ('group-event', 4500, NULL, 1, 0, 1, 0, 0),
          ('self-later', 5000, 'Sent after', 0, 1, 0, 0, 0),
          ('edited-old', 1500, 'Edited much later', 1, 0, 0, 0, 6000),
          ('elsewhere', 2000, 'Other chat', 1, 0, 0, 0, 0);
        INSERT INTO chat_message_join (chat_id, message_id, message_date) VALUES
          (1, 1, 2000), (1, 2, 3000), (1, 3, 2000), (1, 4, 1000), (1, 5, 2000), (1, 6, 2500),
          (1, 7, 4000), (1, 8, 4500), (1, 9, 5000), (1, 10, 1500), (2, 11, 2000),
          (1, 2, 3000);
        """)
        return (database.store, database.url)
    }

    @Test("Only visible incoming Messages newer than the anchor count, ordered by date then ROWID")
    func ordersByDateThenRowId() throws {
        let (store, url) = try Self.store()
        defer { try? FileManager.default.removeItem(at: url) }
        let unseen = try store.newestIncomingMessages(conversationId: Self.chat, afterMessageId: "anchor")
        // older-high (higher ROWID), tie-low (lower ROWID), edited-old, tapback, group-event and self-later
        // must not block; tie-high and newer-low are genuinely after what the caller read, and newer-low's
        // duplicate join row still yields it once.
        #expect(unseen.map(\.id) == ["tie-high", "newer-low"])
        #expect(unseen.first?.sender == "+15550100101")
    }

    @Test("A self-authored anchor compares by its own date")
    func selfAuthoredAnchor() throws {
        let (store, url) = try Self.store()
        defer { try? FileManager.default.removeItem(at: url) }
        let unseen = try store.newestIncomingMessages(conversationId: Self.chat, afterMessageId: "mine")
        #expect(unseen.map(\.id) == ["newer-low"])
    }

    @Test("A multipart anchor ID resolves to its bare Message", arguments: ["anchor_1", "anchor_0"])
    func multipartAnchor(anchor: String) throws {
        let (store, url) = try Self.store()
        defer { try? FileManager.default.removeItem(at: url) }
        let unseen = try store.newestIncomingMessages(conversationId: Self.chat, afterMessageId: anchor)
        #expect(unseen.map(\.id) == ["tie-high", "newer-low"])
    }

    @Test("Nothing newer than the newest visible Message never blocks")
    func latestAnchorIsClear() throws {
        let (store, url) = try Self.store()
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try store.newestIncomingMessages(conversationId: Self.chat, afterMessageId: "newer-low").isEmpty)
    }

    @Test("An anchor from another Conversation exits 3")
    func wrongChatAnchor() throws {
        let (store, url) = try Self.store()
        defer { try? FileManager.default.removeItem(at: url) }
        let error = #expect(throws: SmithError.self) {
            _ = try store.newestIncomingMessages(conversationId: Self.chat, afterMessageId: "elsewhere")
        }
        #expect(error?.exitCode == .notFound)
    }

    /// Apple's real `chat_message_join` shape: primary key on `(chat_id, message_id)` plus the date index.
    private struct Row {
        let guid: String
        let date: Int64
        let text: String?
        var body: Data?
    }

    private static func appleStore(_ rows: [Row]) throws -> (SQLiteChatStore, URL) {
        let fixture = try FixtureSQLiteChatDB("""
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT);
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, date INTEGER, text TEXT, attributedBody BLOB,
                              handle_id INTEGER, is_from_me INTEGER, item_type INTEGER DEFAULT 0,
                              is_system_message INTEGER DEFAULT 0, associated_message_type INTEGER DEFAULT 0,
                              date_retracted INTEGER DEFAULT 0, schedule_type INTEGER DEFAULT 0,
                              was_detonated INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER DEFAULT 0,
                                        PRIMARY KEY (chat_id, message_id));
        CREATE INDEX chat_message_join_idx_message_date_id_chat_id
            ON chat_message_join(message_date, message_id, chat_id);
        INSERT INTO chat VALUES (1, '\(chat)'), (2, 'iMessage;-;+15550100102');
        INSERT INTO handle VALUES (1, '+15550100101');
        """)
        let database = try fixture.open()
        defer { sqlite3_close(database) }
        for (index, row) in rows.enumerated() {
            var statement: OpaquePointer?
            let insert = "INSERT INTO message (ROWID, guid, date, text, attributedBody, handle_id, is_from_me) "
                + "VALUES (?, ?, ?, ?, ?, 1, ?)"
            try #require(sqlite3_prepare_v2(database, insert, -1, &statement, nil) == SQLITE_OK)
            sqlite3_bind_int64(statement, 1, Int64(index + 1))
            sqlite3_bind_text(statement, 2, row.guid, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            sqlite3_bind_int64(statement, 3, row.date)
            if let text = row.text {
                sqlite3_bind_text(statement, 4, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            if let body = row.body {
                _ = body.withUnsafeBytes {
                    sqlite3_bind_blob(statement, 5, $0.baseAddress, Int32(body.count),
                                      unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
            }
            sqlite3_bind_int(statement, 6, row.guid == "anchor" ? 1 : 0)
            try #require(sqlite3_step(statement) == SQLITE_DONE)
            sqlite3_finalize(statement)
            let join = "INSERT INTO chat_message_join VALUES (1, \(index + 1), \(row.date))"
            try #require(sqlite3_exec(database, join, nil, nil, nil) == SQLITE_OK)
        }
        return (fixture.store, fixture.url)
    }

    @Test("S-12: the uniform seek uses the covering date index with no temporary B-tree sort")
    func coveringIndexPlanHasNoTempSort() throws {
        let (_, url) = try Self.appleStore([Row(guid: "anchor", date: 750_000_000_000_000_000, text: "a")])
        defer { try? FileManager.default.removeItem(at: url) }
        let database = try FixtureSQLiteChatDB(at: url).open()
        defer { sqlite3_close(database) }
        sqlite3_exec(database, "ANALYZE", nil, nil, nil)
        let sql = SQLiteChatStore.incomingSeekSQL(
            columns: "m.guid, j.message_date, j.message_id, h.id, m.text", filter: "m.is_from_me = 0",
            range: "(j.message_date, j.message_id) > (?, ?)"
        )
        var statement: OpaquePointer?
        try #require(sqlite3_prepare_v2(database, "EXPLAIN QUERY PLAN " + sql, -1, &statement, nil) == SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        var plan: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            plan.append(String(cString: sqlite3_column_text(statement, 3)))
        }
        let index = "COVERING INDEX chat_message_join_idx_message_date_id_chat_id"
        #expect(plan.contains { $0.contains(index) }, "\(plan)")
        #expect(!plan.contains { $0.contains("TEMP B-TREE") }, "\(plan)")
    }

    @Test("S-12: mixed second and nanosecond dates merge by (normalized date, message ID) in both directions")
    func mixedUnitsMergeChronologically() throws {
        let nano: Int64 = 1_000_000_000
        let (store, url) = try Self.appleStore([
            Row(guid: "anchor", date: 700_000_000 * nano, text: "anchor"),
            Row(guid: "legacy-after", date: 700_000_010, text: "seconds after"),
            Row(guid: "nano-before", date: 700_000_005 * nano, text: "ns before legacy"),
            Row(guid: "coincident", date: 700_000_010 * nano, text: "same instant, larger ROWID"),
            Row(guid: "legacy-before", date: 699_999_999, text: "older seconds")
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let unseen = try store.newestIncomingMessages(conversationId: Self.chat, afterMessageId: "anchor")
        #expect(unseen.map(\.id) == ["nano-before", "legacy-after", "coincident"])
    }

    @Test("S-12: attributedBody fills NULL text and retracted, scheduled and detonated rows never count")
    func attributedBodyAndRetractionFilter() throws {
        let base: Int64 = 750_000_000_000_000_000
        let body = NSArchiver.archivedData(withRootObject: NSAttributedString(string: "Typed in a new bubble"))
        let (store, url) = try Self.appleStore([
            Row(guid: "anchor", date: base, text: "anchor"), Row(guid: "rich", date: base + 1, text: nil, body: body),
            Row(guid: "gone", date: base + 2, text: "unsent"), Row(guid: "later", date: base + 3, text: "scheduled"),
            Row(guid: "boom", date: base + 4, text: "detonated")
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        try FixtureSQLiteChatDB(at: url).execute(
            "UPDATE message SET date_retracted = 1 WHERE guid = 'gone';"
                + "UPDATE message SET schedule_type = 2 WHERE guid = 'later';"
                + "UPDATE message SET was_detonated = 1 WHERE guid = 'boom';"
        )
        let unseen = try store.newestIncomingMessages(conversationId: Self.chat, afterMessageId: "anchor")
        #expect(unseen.map(\.id) == ["rich"])
        #expect(unseen.first?.text == "Typed in a new bubble")
    }
}

extension MessagesExpectLatestOrderingTests {
    @Test("Legacy second-resolution and nanosecond dates decode to the same preview timestamp")
    func legacySecondsAndNanosecondsDecodeIdentically() throws {
        let database = try FixtureSQLiteChatDB("""
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT);
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, date INTEGER, handle_id INTEGER, text TEXT,
                              is_from_me INTEGER);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER);
        INSERT INTO chat VALUES (1, 'iMessage;-;+14155550177');
        INSERT INTO handle VALUES (1, '+14155550177');
        INSERT INTO message VALUES (1, 'anchor', 0, 1, 'anchor', 1),
            (2, 'legacy', 700000000, 1, 'legacy seconds', 0),
            (3, 'current', 700000000000000000, 1, 'nanoseconds', 0);
        INSERT INTO chat_message_join VALUES (1, 1, 0), (1, 2, 700000000), (1, 3, 700000000000000000);
        """)
        defer { database.remove() }

        let previews = try database.store
            .newestIncomingMessages(conversationId: "iMessage;-;+14155550177", afterMessageId: "anchor")
        let expected = ISO8601DateFormatter().string(from: Date(timeIntervalSinceReferenceDate: 700_000_000))
        #expect(previews.map(\.id) == ["legacy", "current"])
        #expect(previews.map(\.timestamp) == [expected, expected])
    }
}

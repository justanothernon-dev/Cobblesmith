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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("el-\(UUID().uuidString.prefix(8)).db")
        var database: OpaquePointer?
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        let schema = """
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
        """
        try #require(sqlite3_exec(database, schema, nil, nil, nil) == SQLITE_OK)
        return (SQLiteChatStore(databaseURL: url), url)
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
}

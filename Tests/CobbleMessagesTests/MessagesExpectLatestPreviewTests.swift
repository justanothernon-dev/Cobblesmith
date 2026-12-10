import CobbleMessages
import Foundation
import SQLite3
import Testing

@Suite("--expect-latest Message previews")
struct MessagesExpectLatestPreviewTests {
    @Test("Legacy second-resolution and nanosecond dates decode to the same preview timestamp")
    func legacySecondsAndNanosecondsDecodeIdentically() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var database: OpaquePointer?
        try #require(sqlite3_open(file.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        let schema = """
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
        """
        try #require(sqlite3_exec(database, schema, nil, nil, nil) == SQLITE_OK)

        let previews = try SQLiteChatStore(databaseURL: file)
            .newestIncomingMessages(conversationId: "iMessage;-;+14155550177", afterMessageId: "anchor")
        let expected = ISO8601DateFormatter().string(from: Date(timeIntervalSinceReferenceDate: 700_000_000))
        #expect(previews.map(\.id) == ["legacy", "current"])
        #expect(previews.map(\.timestamp) == [expected, expected])
    }
}

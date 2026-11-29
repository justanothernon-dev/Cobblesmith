import Foundation
@testable import GrannyCore
@testable import GrannyMessages
import SQLite3
import Testing

struct MessagesRound3FixesUnitTests {
    @Test func multiChatJoinDeduplicationPreservesRawSQLHitLimit() throws {
        let searchDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-r3-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: searchDB) }
        var database: OpaquePointer?
        try #require(sqlite3_open(searchDB.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        let sql = """
            CREATE TABLE chat (guid TEXT);
            CREATE TABLE handle (id TEXT);
            CREATE TABLE message (guid TEXT, handle_id INTEGER, is_from_me INTEGER,
                date INTEGER, cache_has_attachments INTEGER);
            CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER);
            INSERT INTO chat VALUES ('c1'), ('c2');
            INSERT INTO message VALUES ('m1', 1, 1, 800000003000000000, 0),
                ('m2', 1, 1, 800000002000000000, 0), ('m3', 1, 1, 800000001000000000, 0);
            INSERT INTO chat_message_join VALUES (1, 1), (2, 1), (1, 2), (1, 3);
            """
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)

        let batch = try SQLiteChatStore(databaseURL: searchDB)
            .indexedSearchRows(matching: IndexedSearchFilter(fromMe: true), limit: 3)
        #expect(batch.rows.count == 2 && batch.hitLimit == true)

        let unlimited = try SQLiteChatStore(databaseURL: searchDB)
            .indexedSearchRows(matching: IndexedSearchFilter(fromMe: true), limit: 10)
        #expect(unlimited.rows.count == 3 && unlimited.hitLimit == false)
    }
}

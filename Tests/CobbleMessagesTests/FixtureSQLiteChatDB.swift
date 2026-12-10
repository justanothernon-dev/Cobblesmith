import Foundation
import SQLite3
import Testing
@testable import CobbleMessages

/// A throwaway synthetic `chat.db`. Each test supplies its own minimal schema and invented rows.
struct FixtureSQLiteChatDB {
    let url: URL

    init(_ sql: String = "", at url: URL? = nil) throws {
        self.url = url ?? FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID()).db")
        try execute(sql)
    }

    var store: SQLiteChatStore { SQLiteChatStore(databaseURL: url) }

    func execute(_ sql: String) throws {
        let database = try open()
        defer { sqlite3_close(database) }
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    }

    /// A writable connection for tests that bind blobs, read query plans or hold a lock. The caller closes it.
    func open() throws -> OpaquePointer {
        var database: OpaquePointer?
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        return try #require(database)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(atPath: url.path + "-journal")
    }
}

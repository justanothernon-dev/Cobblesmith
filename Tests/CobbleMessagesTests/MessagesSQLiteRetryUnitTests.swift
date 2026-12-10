import Foundation
import SmithCore
import SQLite3
import Testing
@testable import CobbleMessages

struct MessagesSQLiteRetryUnitTests {
    @Test("A persistent chat.db lock retries setup without running body and reports a query failure")
    func reportsQueryFailureAfterBusyRetries() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("messages-sqlite-retry-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("chat.db")

        var writer: OpaquePointer?
        defer { sqlite3_close(writer) }
        try #require(sqlite3_open(url.path, &writer) == SQLITE_OK)
        try #require(sqlite3_exec(
            writer, "PRAGMA journal_mode = DELETE; CREATE TABLE attachment (guid TEXT); BEGIN EXCLUSIVE;",
            nil, nil, nil
        ) == SQLITE_OK)

        let store = SQLiteChatStore(databaseURL: url)
        var attempts = 0
        do {
            try store.withReadOnlyDatabase { connection in
                attempts += 1
                _ = try connection.query("SELECT guid FROM attachment") { $0.string(at: 0) }
            }
            Issue.record("Expected a query failure while the writer held the exclusive lock.")
        } catch let error as SmithError {
            #expect(error.code == "messages_database_query_failed")
            #expect(error.exitCode == .runtimeOrUncertainFailure)
        }
        // Snapshot setup retries `.busy` before acquiring the read lock and never invokes `body` while locked.
        #expect(attempts == 0)
    }
}

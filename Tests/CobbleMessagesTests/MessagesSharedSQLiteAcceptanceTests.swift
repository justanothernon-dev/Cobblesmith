@testable import CobbleMessages
import Foundation
import SmithCore
import SQLite3
import Testing

@Suite("Messages Shared SQLite Migration Acceptance")
struct MessagesSharedSQLiteAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("CobbleMessages routes chat.db queries through SmithSQLite with zero raw SQLite3 wrappers across domains")
    func messagesDropsRawSQLiteWrapperAndImportsSmithSQLite() throws {
        let messagesDir = repoRoot.appendingPathComponent("Sources/CobbleMessages", isDirectory: true)
        let files = try swiftFiles(in: messagesDir)
        var sawSmithSQLite = false
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(
                !source.contains("import SQLite3"),
                "Unexpected raw SQLite3 import in CobbleMessages/\(file.lastPathComponent)"
            )
            #expect(
                !source.contains("sqlite3_open_v2"),
                "Unexpected raw sqlite3_open_v2 in CobbleMessages/\(file.lastPathComponent)"
            )
            if source.contains("import SmithSQLite") {
                sawSmithSQLite = true
            }
        }
        #expect(sawSmithSQLite)
    }

    @Test("SQLiteChatStore retries transient busy locks cleanly and preserves read-only and unavailable error codes")
    func sqliteChatStoreRetriesTransientBusyLocksAndPreservesErrors() throws {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-chat-\(UUID().uuidString).db")
        let missingStore = SQLiteChatStore(databaseURL: missingURL)
        do {
            _ = try missingStore.isQueryOnlyEnabled()
            Issue.record("Expected missing chat.db to throw messages_database_unavailable")
        } catch let error as SmithError {
            #expect(error.code == "messages_database_unavailable")
            #expect(error.missingPermission == nil)
            #expect(error.exitCode == .runtimeOrUncertainFailure)
        }

        let dbURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("busy-chat-\(UUID().uuidString).db")
        defer {
            try? FileManager.default.removeItem(at: dbURL)
            try? FileManager.default.removeItem(atPath: dbURL.path + "-journal")
        }
        let database = try FixtureSQLiteChatDB("""
            PRAGMA journal_mode=DELETE;
            CREATE TABLE attachment(ROWID INTEGER PRIMARY KEY, guid TEXT, filename TEXT);
            INSERT INTO attachment(guid, filename) VALUES ('att-1', '/bin/sh');
            """, at: dbURL)
        let writer = try database.open()
        defer { sqlite3_close(writer) }

        let store = database.store
        #expect(try store.isQueryOnlyEnabled() == true)
        let refused = #expect(throws: SmithError.self) {
            try store.withReadOnlyDatabase { try $0.execute("CREATE TABLE cobble_write_probe (value INTEGER)") }
        }
        #expect(refused?.code == "messages_database_read_only_violation" && refused?.retrySafe == false)

        let lockSQL = "BEGIN EXCLUSIVE; INSERT INTO attachment(guid, filename) VALUES ('att-2', '/bin/ls');"
        sqlite3_exec(writer, lockSQL, nil, nil, nil)
        let releaseDone = DispatchSemaphore(value: 0)
        let rawWriter = Int(bitPattern: writer)
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + .milliseconds(45)) {
            if let handle = OpaquePointer(bitPattern: rawWriter) {
                sqlite3_exec(handle, "COMMIT;", nil, nil, nil)
            }
            releaseDone.signal()
        }

        let resolved = try store.withReadOnlyDatabase { connection in
            try connection.query("SELECT filename FROM attachment WHERE guid = 'att-2'") { $0.string(at: 0) }
        }
        releaseDone.wait()
        #expect(resolved == ["/bin/ls"])
    }

    @Test("A persistent chat.db lock retries setup without running body and reports a query failure")
    func reportsQueryFailureAfterBusyRetries() throws {
        let database = try FixtureSQLiteChatDB("PRAGMA journal_mode = DELETE; CREATE TABLE attachment (guid TEXT);")
        defer { database.remove() }
        let writer = try database.open()
        defer { sqlite3_close(writer) }
        try #require(sqlite3_exec(writer, "BEGIN EXCLUSIVE;", nil, nil, nil) == SQLITE_OK)

        var attempts = 0
        do {
            try database.store.withReadOnlyDatabase { connection in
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

    private func swiftFiles(in directory: URL) throws -> [URL] {
        var found: [URL] = []
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "swift" {
                found.append(url)
            }
        }
        return found
    }
}

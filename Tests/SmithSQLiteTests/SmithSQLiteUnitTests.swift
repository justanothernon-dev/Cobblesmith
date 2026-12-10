import Foundation
import SmithSQLite
import SQLite3
import Testing

private final class TempSQLiteFixture {
    let path: String

    init(setupSQL: String) throws {
        path = FileManager.default.temporaryDirectory
            .appendingPathComponent("smith-sqlite-unit-\(UUID().uuidString).db").path
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let handle else {
            if let handle { sqlite3_close(handle) }
            throw NSError(domain: "TempSQLiteFixture", code: 1)
        }
        defer { sqlite3_close(handle) }
        guard sqlite3_exec(handle, setupSQL, nil, nil, nil) == SQLITE_OK else {
            let message = sqlite3_errmsg(handle).map { String(cString: $0) } ?? "setup failed"
            throw NSError(domain: "TempSQLiteFixture", code: 2, userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    deinit {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }
    }
}

private enum TestFailure: Error, Equatable {
    case deliberate
}

@Suite("SmithSQLite Unit Tests")
struct SmithSQLiteUnitTests {
    @Test("Bindings and row getters round-trip all SQLite types and survive statement advancement")
    func bindingsAndRowCopying() throws {
        let fixture = try TempSQLiteFixture(
            setupSQL: """
            CREATE TABLE records (
                id INTEGER PRIMARY KEY, name TEXT, ratio REAL, flag INTEGER,
                timestamp REAL, payload BLOB, empty_blob BLOB, note TEXT
            );
            INSERT INTO records VALUES (1, 'alpha', 2.5, 1, 100.0, X'DEADBEEF', X'', NULL);
            INSERT INTO records VALUES (2, 'beta-π', 0.0, 0, 200.5, X'0102', X'', 'memo');
            """
        )

        var capturedRows: [SmithSQLiteRow] = []
        try SmithSQLiteDatabase.withSnapshot(at: fixture.path) { connection in
            let bindings: [SmithSQLiteValue] = [1, "alpha", 2.5, nil, .blob(Data())]
            let filterSQL = """
                SELECT id FROM records
                WHERE id = ? AND name = ? AND ratio = ? AND note IS ? AND empty_blob = ?
                """
            let matched = try connection.query(filterSQL, bindings: bindings) { $0.int("id") }
            #expect(matched == [1])

            try connection.forEachRow(
                "SELECT id, name, ratio, flag, timestamp, payload, empty_blob, note FROM records ORDER BY id"
            ) { capturedRows.append($0) }
        }

        // Verify copied rows remain intact after statement finalization and connection close.
        #expect(capturedRows.count == 2)
        let first = capturedRows[0]
        #expect(first.columnNames == ["id", "name", "ratio", "flag", "timestamp", "payload", "empty_blob", "note"])
        #expect(first.int("id") == 1 && first.int64("id") == 1 && first.double("id") == 1.0)
        #expect(first.string("name") == "alpha" && first.double("ratio") == 2.5 && first.bool("flag"))
        #expect(first.dateSinceReferenceDate("timestamp") == Date(timeIntervalSinceReferenceDate: 100.0))
        #expect(first.data("payload") == Data([0xDE, 0xAD, 0xBE, 0xEF]) && first.data("empty_blob") == Data())
        #expect(first.value("note") == .null && first.string("note") == nil && first.value("missing") == .null)

        let second = capturedRows[1]
        #expect(second.int(at: 0) == 2 && second.string(at: 1) == "beta-π")
        #expect(!second.bool("flag") && second.data("note") == Data("memo".utf8))
    }

    @Test("Schema discovery excludes internal sqlite tables and caches columns including generated ones")
    func schemaDiscoveryAndColumnCaching() throws {
        let fixture = try TempSQLiteFixture(
            setupSQL: """
            CREATE TABLE notes (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                body TEXT,
                body_len INTEGER GENERATED ALWAYS AS (length(body)) VIRTUAL
            );
            CREATE TABLE tags (name TEXT);
            """
        )

        try SmithSQLiteDatabase.withSnapshot(at: fixture.path) { connection in
            let tableSet = try connection.tables()
            #expect(tableSet == ["notes", "tags"])

            let firstLookup = try connection.columns(in: "notes")
            let secondLookup = try connection.columns(in: "notes")
            #expect(firstLookup == ["id", "body", "body_len"])
            #expect(secondLookup == firstLookup)
            #expect(try connection.columns(in: "nonexistent").isEmpty)
        }
    }

    @Test("Non-deferred policy, custom body errors, invalid SQL, and DML writes behave predictably")
    func transactionPoliciesAndErrors() throws {
        let fixture = try TempSQLiteFixture(
            setupSQL: "CREATE TABLE items(id INTEGER PRIMARY KEY, val TEXT); INSERT INTO items VALUES (1, 'a');"
        )

        let count = try SmithSQLiteDatabase.withSnapshot(
            at: fixture.path,
            policy: SmithSQLitePolicy(useDeferredSnapshotTransaction: false)
        ) { connection in
            try connection.query("SELECT count(*) AS total FROM items") { $0.int("total") ?? 0 }.first
        }
        #expect(count == 1)

        #expect(throws: TestFailure.deliberate) {
            _ = try SmithSQLiteDatabase.withSnapshot(at: fixture.path) { connection -> Int in
                _ = try connection.query("SELECT id FROM items") { $0.int("id") }
                throw TestFailure.deliberate
            }
        }

        do {
            try SmithSQLiteDatabase.withSnapshot(at: fixture.path) { connection in
                try connection.execute("INSERT INTO items VALUES (2, 'blocked')")
            }
            Issue.record("Expected .readOnlyViolation on INSERT")
        } catch let error as SmithSQLiteError {
            guard case .readOnlyViolation = error else {
                Issue.record("Expected .readOnlyViolation, got \(error)")
                return
            }
        }

        do {
            try SmithSQLiteDatabase.withSnapshot(at: fixture.path) { connection in
                _ = try connection.query("SELECT * FROM missing_table") { $0.int("id") }
            }
            Issue.record("Expected .queryFailed on invalid SQL")
        } catch let error as SmithSQLiteError {
            guard case .queryFailed = error else {
                Issue.record("Expected .queryFailed, got \(error)")
                return
            }
        }
    }

    @Test("Duplicate column names do not crash and remain accessible by index")
    func duplicateColumnNames() throws {
        let fixture = try TempSQLiteFixture(
            setupSQL: "CREATE TABLE pair(x INT); INSERT INTO pair VALUES (10);"
        )

        try SmithSQLiteDatabase.withSnapshot(at: fixture.path) { connection in
            let rows = try connection.query("SELECT x, x + 1 AS x FROM pair") { $0 }
            #expect(rows.count == 1)
            #expect(rows[0].int("x") == 10)
            #expect(rows[0].int(at: 0) == 10)
            #expect(rows[0].int(at: 1) == 11)
        }
    }

    @Test("Escaped SmithSQLiteConnection rejects operations cleanly after snapshot closes")
    func escapedConnectionRejectsPostSnapshotOperations() throws {
        let fixture = try TempSQLiteFixture(
            setupSQL: "CREATE TABLE items(id INT); INSERT INTO items VALUES (1);"
        )
        var escaped: SmithSQLiteConnection?
        try SmithSQLiteDatabase.withSnapshot(at: fixture.path) { connection in
            escaped = connection
            let count = try connection.query("SELECT COUNT(*) FROM items") { $0.int(at: 0) }.first ?? 0
            #expect(count == 1)
        }
        let held = try #require(escaped)
        #expect(!held.isDatabaseReadOnly)
        #expect(throws: SmithSQLiteError.self) {
            _ = try held.query("SELECT id FROM items") { $0.int(at: 0) }
        }
    }

    @Test("Immutable URI opener reads WAL databases cleanly without creating sidecars and escapes URI characters")
    func immutableURISnapshotReadsWithoutSidecars() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("smith-imm-\(UUID().uuidString.prefix(8))#q?%25", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbPath = dir.appendingPathComponent("store#1?v%2.sqlite").path
        var handle: OpaquePointer?
        #expect(sqlite3_open_v2(dbPath, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        let database = try #require(handle)
        #expect(sqlite3_exec(
            database,
            "PRAGMA journal_mode = WAL; CREATE TABLE notes(id INT, body TEXT); INSERT INTO notes VALUES (7, 'clean');",
            nil, nil, nil
        ) == SQLITE_OK)
        #expect(sqlite3_close(database) == SQLITE_OK)
        try? FileManager.default.removeItem(atPath: dbPath + "-wal")
        try? FileManager.default.removeItem(atPath: dbPath + "-shm")

        let policy = SmithSQLitePolicy(useDeferredSnapshotTransaction: false, immutable: true)
        let body = try SmithSQLiteDatabase.withSnapshot(at: dbPath, policy: policy) { connection in
            #expect(connection.isDatabaseReadOnly)
            return try connection.query("SELECT body FROM notes WHERE id = ?", bindings: [.integer(7)]) {
                $0.string(at: 0)
            }.first ?? nil
        }
        #expect(body == "clean")
        #expect(!FileManager.default.fileExists(atPath: dbPath + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: dbPath + "-shm"))
    }
}

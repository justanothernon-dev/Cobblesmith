import Darwin
import Foundation
import SmithSQLite
import SQLite3
import Testing

private final class WALFixture {
    let path: String
    private var writer: OpaquePointer?

    init() throws {
        path = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-wal-\(UUID().uuidString).db").path
        guard sqlite3_open_v2(path, &writer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            throw NSError(domain: "WALFixture", code: 1)
        }
        try exec("PRAGMA journal_mode=WAL;")
        try exec("CREATE TABLE items(id INTEGER PRIMARY KEY, label TEXT, score REAL, payload BLOB);")
        try exec("INSERT INTO items VALUES (1, 'checkpointed', 1.5, X'CAFE');")
        try exec("PRAGMA wal_checkpoint(TRUNCATE);")
        try exec("INSERT INTO items VALUES (2, 'live-wal', 2.5, X'BEEF');")
    }

    func setReadOnlyPermissions() throws {
        for suffix in ["", "-wal", "-shm"] where chmod(path + suffix, 0o444) != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    func restoreWritablePermissions() {
        for suffix in ["", "-wal", "-shm"] {
            _ = chmod(path + suffix, 0o644)
        }
    }

    deinit {
        restoreWritablePermissions()
        sqlite3_close(writer)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "WALFixture", code: 2)
        }
    }
}

@Suite("SmithSQLite Shared Read-Only Engine Acceptance")
struct SmithSQLiteAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Manifest declares SmithSQLite with zero external dependencies and retains upstream notices")
    func manifestAndThirdPartyNoticesHold() throws {
        let manifest = try String(contentsOf: repoRoot.appendingPathComponent("Package.swift"), encoding: .utf8)
        #expect(manifest.contains(#".library(name: "SmithSQLite", targets: ["SmithSQLite"])"#))
        #expect(manifest.contains(#"name: "SmithSQLite""#))

        let notices = try String(
            contentsOf: repoRoot.appendingPathComponent("THIRD_PARTY_NOTICES.md"),
            encoding: .utf8
        )
        #expect(notices.contains("SmithSQLite"))
        #expect(notices.contains("LadderKit"))
        #expect(notices.contains("apple-pim"))
    }

    @Test("WALFixture reads both checkpointed and live uncheckpointed rows on 0444 files")
    func walFixtureReadsLiveJournalOnReadOnlyFiles() throws {
        let fixture = try WALFixture()
        try fixture.setReadOnlyPermissions()
        defer { fixture.restoreWritablePermissions() }

        let records = try SmithSQLiteDatabase.withSnapshot(at: fixture.path) { connection in
            #expect(connection.isDatabaseReadOnly == true)
            #expect(try connection.isQueryOnly == true)
            #expect(try connection.tables().contains("items"))
            #expect(try connection.columns(in: "items") == ["id", "label", "score", "payload"])
            return try connection.query(
                "SELECT id, label, score, payload FROM items WHERE id >= ? ORDER BY id",
                bindings: [.integer(1)]
            ) { row in
                (
                    id: row.int("id") ?? -1,
                    label: row.string("label") ?? "",
                    score: row.double("score") ?? 0,
                    payload: row.data("payload") ?? Data()
                )
            }
        }

        #expect(records.count == 2)
        #expect(records[0].id == 1 && records[0].label == "checkpointed")
        #expect(records[0].score == 1.5 && records[0].payload == Data([0xCA, 0xFE]))
        #expect(records[1].id == 2 && records[1].label == "live-wal")
        #expect(records[1].score == 2.5 && records[1].payload == Data([0xBE, 0xEF]))
    }

    @Test("Write attempts, missing files, and unreadable files map to typed SmithSQLiteError cases")
    func writeRefusalAndErrorTranslation() throws {
        let fixture = try WALFixture()
        do {
            try SmithSQLiteDatabase.withSnapshot(at: fixture.path) { connection in
                try connection.execute("CREATE TABLE forbidden(id INT)")
            }
            Issue.record("Expected read-only connection to reject CREATE TABLE")
        } catch let error as SmithSQLiteError {
            guard case .readOnlyViolation = error else {
                Issue.record("Expected .readOnlyViolation, got \(error)")
                return
            }
        }

        let missingPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString).db").path
        #expect(throws: SmithSQLiteError.notFound(path: missingPath)) {
            _ = try SmithSQLiteDatabase.withSnapshot(at: missingPath) { _ in 1 }
        }

        if geteuid() != 0 {
            let deniedPath = FileManager.default.temporaryDirectory
                .appendingPathComponent("denied-\(UUID().uuidString).db").path
            FileManager.default.createFile(atPath: deniedPath, contents: Data())
            _ = chmod(deniedPath, 0o000)
            defer {
                _ = chmod(deniedPath, 0o600)
                try? FileManager.default.removeItem(atPath: deniedPath)
            }
            do {
                _ = try SmithSQLiteDatabase.withSnapshot(at: deniedPath) { _ in 1 }
                Issue.record("Expected .permissionDenied on 0000 file")
            } catch let error as SmithSQLiteError {
                guard case .permissionDenied = error else {
                    Issue.record("Expected .permissionDenied, got \(error)")
                    return
                }
            }
        }
    }

    @Test("Busy locks retry cleanly when released within budget and fail as .busy when exhausted")
    func busyLockRetriesAndExhaustion() throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-busy-\(UUID().uuidString).db").path
        defer {
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.removeItem(atPath: path + "-journal")
        }

        var writer: OpaquePointer?
        guard sqlite3_open_v2(path, &writer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else {
            Issue.record("Could not open writer database")
            return
        }
        defer { sqlite3_close(writer) }
        let seedSQL = "PRAGMA journal_mode=DELETE; CREATE TABLE t(x INT); INSERT INTO t VALUES (7);"
        sqlite3_exec(writer, seedSQL, nil, nil, nil)
        sqlite3_exec(writer, "BEGIN EXCLUSIVE; INSERT INTO t VALUES (8);", nil, nil, nil)

        do {
            _ = try SmithSQLiteDatabase.withSnapshot(
                at: path,
                policy: SmithSQLitePolicy(busyTimeoutMilliseconds: 10, maxBusyRetries: 1, retryBackoffMilliseconds: 10)
            ) { conn in
                try conn.query("SELECT x FROM t") { $0.int("x") }
            }
            Issue.record("Expected .busy when exclusive writer holds lock")
        } catch let error as SmithSQLiteError {
            guard case .busy = error else {
                Issue.record("Expected .busy, got \(error)")
                return
            }
        }

        let releaseDone = DispatchSemaphore(value: 0)
        let rawWriter = Int(bitPattern: writer)
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(45)) {
            if let handle = OpaquePointer(bitPattern: rawWriter) {
                sqlite3_exec(handle, "COMMIT;", nil, nil, nil)
            }
            releaseDone.signal()
        }
        let values = try SmithSQLiteDatabase.withSnapshot(
            at: path,
            policy: SmithSQLitePolicy(busyTimeoutMilliseconds: 15, maxBusyRetries: 5, retryBackoffMilliseconds: 25)
        ) { conn in
            try conn.query("SELECT x FROM t ORDER BY x") { $0.int("x") ?? 0 }
        }
        releaseDone.wait()
        #expect(values == [7, 8])
    }
}

import Foundation
import SmithCore
import SmithSQLite
import SmithTestSupport
import SQLite3
import Synchronization
import Testing

@Suite("SmithSQLite At-Most-Once Snapshot and WAL Query Error Lock (S-14)")
struct SQLiteSnapshotRetryLockTests {
    @Test("S-14: withSnapshot executes body at most once even when body throws SmithSQLiteError.busy")
    func withSnapshotNeverReplaysBodyOnBusy() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-sql-lock-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("snapshot.sqlite")
        var handle: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        let writer = try #require(handle)
        defer { sqlite3_close(writer) }
        #expect(sqlite3_exec(writer, "PRAGMA journal_mode = WAL; CREATE TABLE items(id INT);", nil, nil, nil)
                == SQLITE_OK)

        let invocations = Mutex(0)
        let policy = SmithSQLitePolicy(busyTimeoutMilliseconds: 50, maxBusyRetries: 3, retryBackoffMilliseconds: 10)
        let thrown = #expect(throws: SmithSQLiteError.self) {
            try SmithSQLiteDatabase.withSnapshot(at: dbURL.path, policy: policy) { _ -> Int in
                invocations.withLock { $0 += 1 }
                throw SmithSQLiteError.busy(sqliteCode: SQLITE_BUSY, message: "simulated mid-body busy")
            }
        }
        if case .busy = thrown {
            // Expected
        } else {
            Issue.record("Expected SmithSQLiteError.busy, got \(String(describing: thrown))")
        }
        #expect(invocations.withLock { $0 } == 1, "withSnapshot must execute body at most once")
    }

    @Test("S-14: SmithSQLiteWALStore maps .queryFailed to store_query_failed exit 5 retrySafe false")
    func walStoreMapsQueryFailedTruthfully() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-wal-lock-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("wal.sqlite")
        var handle: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        let writer = try #require(handle)
        defer { sqlite3_close(writer) }
        #expect(sqlite3_exec(writer, "PRAGMA journal_mode = WAL; CREATE TABLE t(id INT);", nil, nil, nil) == SQLITE_OK)

        let env = FixtureSystemEnvironment(snapshot: SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: [],
            permissions: PermissionSummary(fullDiskAccess: .granted),
            phoneNumberMetadataReady: true,
            bundledSkills: []
        ))
        let errors = SmithSQLiteWALStoreErrors(
            fullDiskAccessRequired: { _ in
                SmithError(code: "fda", message: "fda", exitCode: .permissionOrGuardBlocked)
            },
            notReady: { SmithError(code: "not_ready", message: "not ready", exitCode: .runtimeOrUncertainFailure) },
            busy: { SmithError(code: "busy", message: "busy", exitCode: .runtimeOrUncertainFailure) }
        )
        let store = SmithSQLiteWALStore()
        let err = #expect(throws: SmithError.self) {
            try store.read(at: dbURL, environment: env, errors: errors) { connection -> Int in
                try connection.query("SELECT * FROM nonexistent_table_lock_test") { _ in 1 }.count
            }
        }
        #expect(err?.code == "store_query_failed")
        #expect(err?.exitCode == SmithExitCode.runtimeOrUncertainFailure)
        #expect(err?.retrySafe == false)
    }
}

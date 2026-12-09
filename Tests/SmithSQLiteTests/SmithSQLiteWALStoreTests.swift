import Darwin
import Foundation
import SmithCore
import SmithSQLite
import SmithTestSupport
import SQLite3
import Testing

private final class WALTestDatabase {
    let directoryURL: URL
    let databaseURL: URL
    private var writer: OpaquePointer?

    init() throws {
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-wal-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        databaseURL = directoryURL.appendingPathComponent("Store.sqlitedb")
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(databaseURL.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            throw NSError(domain: "WALTestDatabase", code: 1)
        }
        writer = handle
        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA wal_autocheckpoint = 0;")
        try execute("CREATE TABLE records(id INTEGER PRIMARY KEY, title TEXT NOT NULL);")
        try execute("INSERT INTO records(id, title) VALUES (1, 'baseline');")
        try execute("PRAGMA wal_checkpoint(TRUNCATE);")
        try execute("INSERT INTO records(id, title) VALUES (2, 'uncheckpointed-wal');")
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "WALTestDatabase", code: 2)
        }
    }

    func closeWriter() {
        if let writer {
            sqlite3_close(writer)
            self.writer = nil
        }
    }

    deinit {
        closeWriter()
        try? FileManager.default.removeItem(at: directoryURL)
    }
}

@Suite("SmithSQLiteWALStore Fail-Closed WAL and Freshness Tests")
struct SmithSQLiteWALStoreTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static let testErrors = SmithSQLiteWALStoreErrors(
        fullDiskAccessRequired: { state in
            SmithError(
                code: "full_disk_access_required",
                message: "Full Disk Access is required.",
                exitCode: .permissionOrGuardBlocked,
                missingPermission: "full_disk_access",
                status: state.rawValue
            )
        },
        notReady: {
            SmithError(
                code: "test_store_not_ready",
                message: "Store is not ready.",
                exitCode: .runtimeOrUncertainFailure,
                retrySafe: true
            )
        },
        busy: {
            SmithError(
                code: "test_store_busy",
                message: "Store is busy.",
                exitCode: .runtimeOrUncertainFailure,
                retrySafe: true
            )
        }
    )

    private func makeEnvironment(fullDiskAccess: TCCGrantState) -> FixtureSystemEnvironment {
        let snapshot = SystemSnapshot(
            bundleIdentifier: "com.cobblesmith.host",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local",
            entitlements: [],
            permissions: PermissionSummary(fullDiskAccess: fullDiskAccess),
            phoneNumberMetadataReady: true,
            bundledSkills: []
        )
        return FixtureSystemEnvironment(snapshot: snapshot)
    }

    @Test("S-03: Full Disk Access states other than granted fail closed before opening store paths")
    func fullDiskAccessNonGrantedFailsClosedBeforeOpeningStore() {
        let store = SmithSQLiteWALStore()
        let nonexistentURL = URL(fileURLWithPath: "/nonexistent-protected-root/Store.sqlitedb")

        for state in [TCCGrantState.denied, .restricted, .unknown, .notDetermined] {
            let env = makeEnvironment(fullDiskAccess: state)
            do {
                _ = try store.read(
                    at: nonexistentURL,
                    environment: env,
                    executionMode: .permissionHost,
                    errors: Self.testErrors
                ) { _ in 1 }
                Issue.record("Expected full_disk_access_required for state \(state.rawValue)")
            } catch let error as SmithError {
                #expect(error.code == "full_disk_access_required")
                #expect(error.exitCode == .permissionOrGuardBlocked)
                #expect(error.missingPermission == "full_disk_access")
                #expect(error.status == state.rawValue)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    @Test("S-03 & S-04: Uncheckpointed WAL rows are visible, freshness computes, and missing -shm fails closed")
    func liveWALVisibilityFreshnessAndMissingShmRefusal() throws {
        let fixture = try WALTestDatabase()
        let store = SmithSQLiteWALStore()
        let grantedEnv = makeEnvironment(fullDiskAccess: .granted)

        #expect(SmithSQLiteWALStore.shmPresent(at: fixture.databaseURL) == true)
        #expect(SmithSQLiteWALStore.walHeaderIndicatesWALMode(at: fixture.databaseURL) == true)
        #expect((SmithSQLiteWALStore.walByteCount(at: fixture.databaseURL) ?? 0) > 0)

        let titles = try store.read(
            at: fixture.databaseURL,
            environment: grantedEnv,
            errors: Self.testErrors
        ) { connection in
            try connection.query("SELECT title FROM records ORDER BY id ASC") { $0.string(at: 0) ?? "" }
        }
        #expect(titles == ["baseline", "uncheckpointed-wal"])

        let mainTime = Date(timeIntervalSince1970: 1_700_000_000)
        let walTime = Date(timeIntervalSince1970: 1_700_003_600)
        try FileManager.default.setAttributes([.modificationDate: mainTime], ofItemAtPath: fixture.databaseURL.path)
        try FileManager.default.setAttributes(
            [.modificationDate: walTime],
            ofItemAtPath: fixture.databaseURL.path + "-wal"
        )
        let freshness = SmithSQLiteWALStore.freshness(at: fixture.databaseURL)
        #expect(freshness.mainModifiedAt == mainTime)
        #expect(freshness.walModifiedAt == walTime)
        #expect(freshness.latestModifiedAt == walTime)
        #expect(freshness.isStale(threshold: 86_400, now: walTime.addingTimeInterval(86_400)) == false)
        #expect(freshness.isStale(threshold: 86_400, now: walTime.addingTimeInterval(86_401)) == true)

        // Copy main DB and non-empty -wal without -shm: must fail closed with notReady (zero immutable=1 fallback).
        let copyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-no-shm-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: copyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: copyDir) }
        let copyDB = copyDir.appendingPathComponent("Store.sqlitedb")
        try FileManager.default.copyItem(at: fixture.databaseURL, to: copyDB)
        try FileManager.default.copyItem(
            atPath: fixture.databaseURL.path + "-wal",
            toPath: copyDB.path + "-wal"
        )
        #expect(SmithSQLiteWALStore.shmPresent(at: copyDB) == false)

        do {
            _ = try store.read(at: copyDB, environment: grantedEnv, errors: Self.testErrors) { _ in 1 }
            Issue.record("Expected notReady when -shm is absent")
        } catch let error as SmithError {
            #expect(error.code == "test_store_not_ready")
            #expect(error.exitCode == .runtimeOrUncertainFailure)
            #expect(error.retrySafe == true)
        }
    }

    @Test("S-03: Exhausted reader permits return busy error and CobbleMail delegates to SmithSQLiteWALStore")
    func permitExhaustionAndCobbleMailMigration() throws {
        let fixture = try WALTestDatabase()
        let singlePermitStore = SmithSQLiteWALStore(maxConcurrentReaders: 1)
        let grantedEnv = makeEnvironment(fullDiskAccess: .granted)

        try singlePermitStore.read(at: fixture.databaseURL, environment: grantedEnv, errors: Self.testErrors) { _ in
            do {
                _ = try singlePermitStore.read(
                    at: fixture.databaseURL,
                    environment: grantedEnv,
                    errors: Self.testErrors
                ) { _ in 1 }
                Issue.record("Expected busy error when reader permits are exhausted")
            } catch let error as SmithError {
                #expect(error.code == "test_store_busy")
                #expect(error.retrySafe == true)
            }
        }

        let afterRelease = try singlePermitStore.read(
            at: fixture.databaseURL,
            environment: grantedEnv,
            errors: Self.testErrors
        ) { connection in
            try connection.query("SELECT COUNT(*) FROM records") { $0.int(at: 0) ?? 0 }.first ?? 0
        }
        #expect(afterRelease == 2)

        let mailIndexSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/CobbleMail/MailIndex.swift"),
            encoding: .utf8
        )
        #expect(mailIndexSource.contains("SmithSQLiteWALStore"))
        #expect(!mailIndexSource.contains("DispatchSemaphore(value: 4)"))
    }

    @Test("S-14: A failing query surfaces store_query_failed (exit 5, not retry-safe) instead of store not ready")
    func queryFailureMapsToStoreQueryFailed() throws {
        let fixture = try WALTestDatabase()
        let store = SmithSQLiteWALStore()
        let grantedEnv = makeEnvironment(fullDiskAccess: .granted)

        let error = #expect(throws: SmithError.self) {
            try store.read(at: fixture.databaseURL, environment: grantedEnv, errors: Self.testErrors) { connection in
                try connection.query("SELECT missing_column FROM records") { $0.string(at: 0) }
            }
        }
        #expect(error?.code == "store_query_failed")
        #expect(error?.exitCode == .runtimeOrUncertainFailure)
        #expect(error?.retrySafe == false)
        #expect(error?.message.hasPrefix("The local Apple store query failed: ") == true)
        #expect(error?.message.contains("missing_column") == true)

        // Errors that are not query failures keep their own mapping.
        let missing = fixture.directoryURL.appendingPathComponent("Absent.sqlitedb")
        let notReady = #expect(throws: SmithError.self) {
            try store.read(at: missing, environment: grantedEnv, errors: Self.testErrors) { _ in 1 }
        }
        #expect(notReady?.code == "test_store_not_ready")
    }
}

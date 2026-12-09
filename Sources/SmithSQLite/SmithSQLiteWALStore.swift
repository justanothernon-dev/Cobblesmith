import Darwin
import Foundation
import SmithCore

/// Modification timestamps for a local SQLite database and its sibling `-wal` file.
public struct StoreFreshness: Sendable, Equatable {
    public let mainModifiedAt: Date?
    public let walModifiedAt: Date?
    public let latestModifiedAt: Date?

    public init(mainModifiedAt: Date?, walModifiedAt: Date?, latestModifiedAt: Date?) {
        self.mainModifiedAt = mainModifiedAt
        self.walModifiedAt = walModifiedAt
        self.latestModifiedAt = latestModifiedAt
    }

    public func isStale(threshold: TimeInterval, now: Date) -> Bool {
        latestModifiedAt.map { now.timeIntervalSince($0) > threshold } ?? false
    }
}

/// Domain-specific `SmithError` factories supplied to `SmithSQLiteWALStore`.
public struct SmithSQLiteWALStoreErrors: Sendable {
    public let fullDiskAccessRequired: @Sendable (TCCGrantState) -> SmithError
    public let notReady: @Sendable () -> SmithError
    public let busy: @Sendable () -> SmithError

    public init(
        fullDiskAccessRequired: @escaping @Sendable (TCCGrantState) -> SmithError,
        notReady: @escaping @Sendable () -> SmithError,
        busy: @escaping @Sendable () -> SmithError
    ) {
        self.fullDiskAccessRequired = fullDiskAccessRequired
        self.notReady = notReady
        self.busy = busy
    }
}

/// Fail-closed read-only WAL snapshot store shared across Mail, Call History, and Voicemail.
public final class SmithSQLiteWALStore: Sendable {
    public static let defaultReaderPermits = 4
    private static let sharedLock = NSLock()
    nonisolated(unsafe) private static var sharedByPath: [String: SmithSQLiteWALStore] = [:]

    public static func shared(for databaseURL: URL) -> SmithSQLiteWALStore {
        let key = databaseURL.standardizedFileURL.path
        sharedLock.lock()
        defer { sharedLock.unlock() }
        if let existing = sharedByPath[key] { return existing }
        let created = SmithSQLiteWALStore()
        sharedByPath[key] = created
        return created
    }

    private let readers: DispatchSemaphore
    private let policy: SmithSQLitePolicy

    public init(
        maxConcurrentReaders: Int = SmithSQLiteWALStore.defaultReaderPermits,
        policy: SmithSQLitePolicy = .default
    ) {
        readers = DispatchSemaphore(value: max(0, maxConcurrentReaders))
        self.policy = policy
    }

    public static func shmPresent(at databaseURL: URL) -> Bool {
        (try? shmIdentity(at: databaseURL)) != nil
    }

    private static func shmIdentity(at url: URL) throws -> (dev_t, ino_t)? {
        var info = stat()
        guard lstat(url.path + "-shm", &info) == 0 else {
            let reason = errno
            if reason == EACCES || reason == EPERM {
                throw SmithSQLiteError.permissionDenied(errno: reason, sqliteCode: nil)
            }
            return nil
        }
        guard info.st_mode & S_IFMT == S_IFREG else { return nil }
        return (info.st_dev, info.st_ino)
    }

    public static func walHeaderIndicatesWALMode(at databaseURL: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: databaseURL) else { return false }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 20), header.count == 20 else { return false }
        return header.suffix(2) == Data([2, 2])
    }

    public static func walByteCount(at databaseURL: URL) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: databaseURL.path + "-wal")
        return (attributes?[.size] as? NSNumber)?.int64Value
    }

    public static func freshness(at databaseURL: URL) -> StoreFreshness {
        func modified(_ path: String) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        }
        let main = modified(databaseURL.path)
        let wal = modified(databaseURL.path + "-wal")
        return StoreFreshness(mainModifiedAt: main, walModifiedAt: wal,
                              latestModifiedAt: [main, wal].compactMap { $0 }.max())
    }

    public func read<T>(
        at databaseURL: URL,
        environment: (any SystemEnvironment)? = nil,
        executionMode: DoctorExecutionMode = .permissionHost,
        errors: SmithSQLiteWALStoreErrors,
        _ body: (SmithSQLiteConnection) throws -> T
    ) throws -> T {
        if let environment {
            let state = environment.fullDiskAccessState(executionMode: executionMode)
            guard state == .granted else { throw errors.fullDiskAccessRequired(state) }
        }
        do {
            guard let before = try Self.shmIdentity(at: databaseURL) else { throw errors.notReady() }
            guard readers.wait(timeout: .now()) == .success else { throw errors.busy() }
            defer { readers.signal() }
            return try SmithSQLiteDatabase.withSnapshot(at: databaseURL.path, policy: policy) { database in
                let mode = try database.query("PRAGMA journal_mode") { $0.string(at: 0) }
                // Opening a database must not silently replace its existing shared-memory file.
                guard mode.first == "wal", let after = try Self.shmIdentity(at: databaseURL), after == before else {
                    throw errors.notReady()
                }
                return try body(database)
            }
        } catch let error as SmithSQLiteError {
            switch error {
            case .permissionDenied:
                throw errors.fullDiskAccessRequired(.denied)
            case .busy:
                throw errors.busy()
            case let .queryFailed(_, detail):
                throw SmithError(
                    code: "store_query_failed",
                    message: "The local Apple store query failed: \(detail)",
                    exitCode: .runtimeOrUncertainFailure,
                    retrySafe: false
                )
            case .notFound, .unavailable, .notReadOnly, .readOnlyViolation:
                throw errors.notReady()
            }
        }
    }
}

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
        false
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

    public init(
        maxConcurrentReaders: Int = SmithSQLiteWALStore.defaultReaderPermits,
        policy: SmithSQLitePolicy = .default
    ) {}

    public static func shmPresent(at databaseURL: URL) -> Bool {
        false
    }

    public static func walHeaderIndicatesWALMode(at databaseURL: URL) -> Bool {
        false
    }

    public static func walByteCount(at databaseURL: URL) -> Int64? {
        nil
    }

    public static func freshness(at databaseURL: URL) -> StoreFreshness {
        StoreFreshness(mainModifiedAt: nil, walModifiedAt: nil, latestModifiedAt: nil)
    }

    public func read<T>(
        at databaseURL: URL,
        environment: (any SystemEnvironment)? = nil,
        executionMode: DoctorExecutionMode = .permissionHost,
        errors: SmithSQLiteWALStoreErrors,
        _ body: (SmithSQLiteConnection) throws -> T
    ) throws -> T {
        throw errors.notReady()
    }
}

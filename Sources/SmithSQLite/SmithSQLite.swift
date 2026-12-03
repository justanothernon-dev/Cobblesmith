import Foundation

/// Typed errors emitted by the shared read-only SQLite module.
public enum SmithSQLiteError: Error, Sendable, Equatable {
    case permissionDenied(errno: Int32, sqliteCode: Int32?)
    case notFound(path: String)
    case unavailable(path: String, errno: Int32?, sqliteCode: Int32?, message: String)
    case notReadOnly(path: String)
    case busy(sqliteCode: Int32, message: String)
    case readOnlyViolation(sqliteCode: Int32, message: String)
    case queryFailed(sqliteCode: Int32, message: String)
}

/// Retry and snapshot configuration for read-only SQLite sessions.
public struct SmithSQLitePolicy: Sendable, Equatable {
    public static let `default` = SmithSQLitePolicy()

    public var busyTimeoutMilliseconds: Int32
    public var maxBusyRetries: Int
    public var retryBackoffMilliseconds: Int
    public var useDeferredSnapshotTransaction: Bool

    public init(
        busyTimeoutMilliseconds: Int32 = 250,
        maxBusyRetries: Int = 2,
        retryBackoffMilliseconds: Int = 50,
        useDeferredSnapshotTransaction: Bool = true
    ) {
        self.busyTimeoutMilliseconds = busyTimeoutMilliseconds
        self.maxBusyRetries = maxBusyRetries
        self.retryBackoffMilliseconds = retryBackoffMilliseconds
        self.useDeferredSnapshotTransaction = useDeferredSnapshotTransaction
    }
}

/// Typed parameter binding or column value in `SmithSQLite`.
public enum SmithSQLiteValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

extension SmithSQLiteValue: ExpressibleByNilLiteral {
    public init(nilLiteral: ()) { self = .null }
}

extension SmithSQLiteValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int64) { self = .integer(value) }
}

extension SmithSQLiteValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .real(value) }
}

extension SmithSQLiteValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .text(value) }
}

/// Borrowed row view copied before advancing the underlying statement.
public struct SmithSQLiteRow {
    public let columnNames: [String]

    public init(columnNames: [String] = []) {
        self.columnNames = columnNames
    }

    public func string(_ column: String) -> String? { nil }
    public func int(_ column: String) -> Int? { nil }
    public func int64(_ column: String) -> Int64? { nil }
    public func double(_ column: String) -> Double? { nil }
    public func bool(_ column: String) -> Bool { false }
    public func dateSinceReferenceDate(_ column: String) -> Date? { nil }
    public func data(_ column: String) -> Data? { nil }
    public func value(_ column: String) -> SmithSQLiteValue { .null }
}

/// Scoped read-only SQLite connection bound to a consistent snapshot.
public final class SmithSQLiteConnection {
    public var isDatabaseReadOnly: Bool { false }

    public var isQueryOnly: Bool {
        get throws { false }
    }

    public func query<T>(
        _ sql: String,
        bindings: [SmithSQLiteValue] = [],
        map: (SmithSQLiteRow) throws -> T
    ) throws -> [T] {
        throw SmithSQLiteError.queryFailed(sqliteCode: 1, message: "Unimplemented")
    }

    public func forEachRow(
        _ sql: String,
        bindings: [SmithSQLiteValue] = [],
        _ visit: (SmithSQLiteRow) throws -> Void
    ) throws {
        throw SmithSQLiteError.queryFailed(sqliteCode: 1, message: "Unimplemented")
    }

    public func execute(_ sql: String) throws {
        throw SmithSQLiteError.queryFailed(sqliteCode: 1, message: "Unimplemented")
    }

    public func columns(in table: String) throws -> Set<String> {
        throw SmithSQLiteError.queryFailed(sqliteCode: 1, message: "Unimplemented")
    }

    public func tables() throws -> Set<String> {
        throw SmithSQLiteError.queryFailed(sqliteCode: 1, message: "Unimplemented")
    }
}

/// Entry point for strictly read-only SQLite snapshot reads.
public enum SmithSQLiteDatabase {
    public static func withSnapshot<T>(
        at path: String,
        policy: SmithSQLitePolicy = .default,
        _ body: (SmithSQLiteConnection) throws -> T
    ) throws -> T {
        throw SmithSQLiteError.unavailable(path: path, errno: nil, sqliteCode: nil, message: "Unimplemented")
    }
}

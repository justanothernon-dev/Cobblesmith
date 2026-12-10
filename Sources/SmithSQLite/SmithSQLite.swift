// Read-only SQLite connection, snapshot, and schema discovery patterns adapted from:
// - LadderKit (tijs/ladder, Apache-2.0, Copyright 2025 Tijs Teulings), modified for Cobblesmith.
// - omarshahine/apple-pim (MIT License, Copyright (c) 2025 Omar Shahine).

import Darwin
import Foundation
import SQLite3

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
    /// Opens via a SQLite `file:<path>?immutable=1` URI without creating `-wal` or `-shm` sidecars.
    public var immutable: Bool

    public init(
        busyTimeoutMilliseconds: Int32 = 250,
        maxBusyRetries: Int = 2,
        retryBackoffMilliseconds: Int = 50,
        useDeferredSnapshotTransaction: Bool = true,
        immutable: Bool = false
    ) {
        self.busyTimeoutMilliseconds = busyTimeoutMilliseconds
        self.maxBusyRetries = maxBusyRetries
        self.retryBackoffMilliseconds = retryBackoffMilliseconds
        self.useDeferredSnapshotTransaction = useDeferredSnapshotTransaction
        self.immutable = immutable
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
public struct SmithSQLiteRow: Sendable, Equatable {
    public let columnNames: [String]
    private let values: [SmithSQLiteValue]
    private let columnIndices: [String: Int]

    public init(columnNames: [String] = []) {
        self.columnNames = columnNames
        self.values = Array(repeating: .null, count: columnNames.count)
        self.columnIndices = Self.indexMap(for: columnNames)
    }

    init(columnNames: [String], values: [SmithSQLiteValue], columnIndices: [String: Int]) {
        self.columnNames = columnNames
        self.values = values
        self.columnIndices = columnIndices
    }

    public func string(_ column: String) -> String? {
        columnIndices[column].flatMap(string(at:))
    }

    public func int(_ column: String) -> Int? {
        columnIndices[column].flatMap(int(at:))
    }

    public func int64(_ column: String) -> Int64? {
        columnIndices[column].flatMap(int64(at:))
    }

    public func double(_ column: String) -> Double? {
        columnIndices[column].flatMap(double(at:))
    }

    public func bool(_ column: String) -> Bool {
        columnIndices[column].map(bool(at:)) ?? false
    }

    public func dateSinceReferenceDate(_ column: String) -> Date? {
        columnIndices[column].flatMap(dateSinceReferenceDate(at:))
    }

    public func data(_ column: String) -> Data? {
        columnIndices[column].flatMap(data(at:))
    }

    public func value(_ column: String) -> SmithSQLiteValue {
        columnIndices[column].map(value(at:)) ?? .null
    }

    public func string(at index: Int) -> String? {
        guard case let .text(text) = value(at: index) else { return nil }
        return text
    }

    public func int(at index: Int) -> Int? {
        int64(at: index).flatMap(Int.init(exactly:))
    }

    public func int64(at index: Int) -> Int64? {
        guard case let .integer(number) = value(at: index) else { return nil }
        return number
    }

    public func double(at index: Int) -> Double? {
        switch value(at: index) {
        case let .real(number): return number
        case let .integer(number): return Double(number)
        default: return nil
        }
    }

    public func bool(at index: Int) -> Bool {
        switch value(at: index) {
        case let .integer(number): return number != 0
        case let .real(number): return number != 0
        default: return false
        }
    }

    public func dateSinceReferenceDate(at index: Int) -> Date? {
        double(at: index).map(Date.init(timeIntervalSinceReferenceDate:))
    }

    public func data(at index: Int) -> Data? {
        switch value(at: index) {
        case let .blob(bytes): return bytes
        case let .text(text): return Data(text.utf8)
        default: return nil
        }
    }

    public func value(at index: Int) -> SmithSQLiteValue {
        guard values.indices.contains(index) else { return .null }
        return values[index]
    }

    static func indexMap(for columnNames: [String]) -> [String: Int] {
        var indices: [String: Int] = [:]
        indices.reserveCapacity(columnNames.count)
        for (index, name) in columnNames.enumerated() where indices[name] == nil {
            indices[name] = index
        }
        return indices
    }
}

/// Entry point for strictly read-only SQLite snapshot reads.
public enum SmithSQLiteDatabase {
    /// Runs `body` once inside a read-only snapshot.
    ///
    /// `.busy` is retried only while the snapshot is being set up (open, `PRAGMA query_only`, `BEGIN DEFERRED`
    /// when transactional, and a schema-page read-lock probe). Once `body` starts, including its commit, a
    /// `.busy` propagates so rows the caller already observed are never replayed.
    public static func withSnapshot<T>(
        at path: String,
        policy: SmithSQLitePolicy = .default,
        _ body: (SmithSQLiteConnection) throws -> T
    ) throws -> T {
        let maxRetries = max(0, policy.maxBusyRetries)
        let backoffSeconds = Double(max(0, policy.retryBackoffMilliseconds)) / 1_000.0
        var attempt = 0

        while true {
            let snapshot: Snapshot
            do {
                snapshot = try openSnapshot(at: path, policy: policy)
            } catch let error as SmithSQLiteError {
                guard case .busy = error, attempt < maxRetries else {
                    throw error
                }
                attempt += 1
                if backoffSeconds > 0 {
                    Thread.sleep(forTimeInterval: backoffSeconds)
                }
                continue
            }
            return try snapshot.run(transactional: policy.useDeferredSnapshotTransaction && !policy.immutable, body)
        }
    }

    /// An open read-only connection whose snapshot setup finished; it closes after `run`.
    private struct Snapshot {
        let handle: OpaquePointer
        let connection: SmithSQLiteConnection

        func run<T>(transactional: Bool, _ body: (SmithSQLiteConnection) throws -> T) throws -> T {
            defer { close() }
            let result = try body(connection)
            if transactional {
                try connection.commitIfActive()
            }
            return result
        }

        func close() {
            connection.rollbackIfActive()
            connection.invalidate()
            sqlite3_close(handle)
        }
    }

    private static func openSnapshot(at path: String, policy: SmithSQLitePolicy) throws -> Snapshot {
        try verifyReadablePath(path)

        var handle: OpaquePointer?
        let openTarget: String
        let openFlags: Int32
        if policy.immutable {
            let escaped = path
                .replacingOccurrences(of: "%", with: "%25")
                .replacingOccurrences(of: "?", with: "%3f")
                .replacingOccurrences(of: "#", with: "%23")
            openTarget = "file:" + escaped + "?immutable=1"
            openFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        } else {
            openTarget = path
            openFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        }
        let openCode = sqlite3_open_v2(openTarget, &handle, openFlags, nil)
        let openErrno = errno

        guard openCode == SQLITE_OK, let handle else {
            let error = translateOpenError(
                path: path,
                code: openCode,
                database: handle,
                fallbackErrno: openErrno
            )
            if let handle {
                sqlite3_close(handle)
            }
            throw error
        }

        let snapshot = Snapshot(handle: handle, connection: SmithSQLiteConnection(handle: handle))
        do {
            sqlite3_extended_result_codes(handle, 1)

            guard sqlite3_db_readonly(handle, "main") == 1 else {
                throw SmithSQLiteError.notReadOnly(path: path)
            }

            let timeoutCode = sqlite3_busy_timeout(handle, max(0, policy.busyTimeoutMilliseconds))
            guard timeoutCode == SQLITE_OK else {
                throw translateError(code: timeoutCode, database: handle)
            }

            try snapshot.connection.execute("PRAGMA query_only = ON;")
            if policy.useDeferredSnapshotTransaction && !policy.immutable {
                try snapshot.connection.execute("BEGIN DEFERRED;")
            }
            // Take the schema-page read lock now so lock contention surfaces before `body` observes rows.
            _ = try snapshot.connection.query("SELECT count(*) FROM sqlite_master;") { _ in () }
            return snapshot
        } catch {
            snapshot.close()
            throw error
        }
    }

    private static func verifyReadablePath(_ path: String) throws {
        if access(path, F_OK) != 0 {
            throw translateAccessError(path: path, reason: errno)
        }
        if access(path, R_OK) != 0 {
            throw translateAccessError(path: path, reason: errno)
        }
    }

    private static func translateAccessError(path: String, reason: Int32) -> SmithSQLiteError {
        if reason == ENOENT || reason == ENOTDIR {
            return .notFound(path: path)
        }
        if reason == EACCES || reason == EPERM {
            return .permissionDenied(errno: reason, sqliteCode: nil)
        }
        return .unavailable(
            path: path,
            errno: reason,
            sqliteCode: nil,
            message: String(cString: strerror(reason))
        )
    }

    private static func translateOpenError(
        path: String,
        code: Int32,
        database: OpaquePointer?,
        fallbackErrno: Int32
    ) -> SmithSQLiteError {
        let primary = code & 0xFF
        let systemErrno = resolveSystemErrno(database: database, fallback: fallbackErrno)
        let message = errorMessage(code: code, database: database, explicitMessage: nil)

        if primary == SQLITE_PERM || primary == SQLITE_AUTH || systemErrno == EACCES || systemErrno == EPERM {
            return .permissionDenied(errno: systemErrno, sqliteCode: code)
        }
        if primary == SQLITE_BUSY || primary == SQLITE_LOCKED {
            return .busy(sqliteCode: code, message: message)
        }
        return .unavailable(
            path: path,
            errno: systemErrno != 0 ? systemErrno : nil,
            sqliteCode: code,
            message: message
        )
    }

    static func translateError(
        code: Int32,
        database: OpaquePointer?,
        explicitMessage: String? = nil
    ) -> SmithSQLiteError {
        let primary = code & 0xFF
        let systemErrno = resolveSystemErrno(database: database, fallback: 0)
        let message = errorMessage(code: code, database: database, explicitMessage: explicitMessage)

        if primary == SQLITE_READONLY {
            return .readOnlyViolation(sqliteCode: code, message: message)
        }
        if primary == SQLITE_BUSY || primary == SQLITE_LOCKED {
            return .busy(sqliteCode: code, message: message)
        }
        if primary == SQLITE_PERM || primary == SQLITE_AUTH || systemErrno == EACCES || systemErrno == EPERM {
            return .permissionDenied(errno: systemErrno, sqliteCode: code)
        }
        return .queryFailed(sqliteCode: code, message: message)
    }

    private static func resolveSystemErrno(database: OpaquePointer?, fallback: Int32) -> Int32 {
        if let database {
            let sqliteErrno = sqlite3_system_errno(database)
            if sqliteErrno != 0 {
                return sqliteErrno
            }
        }
        return fallback
    }

    private static func errorMessage(
        code: Int32,
        database: OpaquePointer?,
        explicitMessage: String?
    ) -> String {
        if let explicitMessage, !explicitMessage.isEmpty {
            return explicitMessage
        }
        if let database, let rawMessage = sqlite3_errmsg(database) {
            return String(cString: rawMessage)
        }
        if let rawMessage = sqlite3_errstr(code) {
            return String(cString: rawMessage)
        }
        return "SQLite error \(code)"
    }
}

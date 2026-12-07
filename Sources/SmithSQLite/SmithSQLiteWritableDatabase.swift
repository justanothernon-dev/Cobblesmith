import Darwin
import Foundation
import SQLite3

/// Owner-only (`0600`, backup-excluded) read-write SQLite database for Cobblesmith-owned local indexes.
/// Apple's own application databases remain strictly behind read-only `SmithSQLiteDatabase` snapshots.
public final class SmithSQLiteWritableDatabase {
    public let path: String
    private let handle: OpaquePointer
    private var statements: [String: OpaquePointer] = [:]

    public init(path: String) throws {
        self.path = path
        try Self.prepareOwnerOnlyFile(at: path)
        var opened: OpaquePointer?
        // The `O_NOFOLLOW` open above already refused a symlinked file; SQLite's own no-follow flag would
        // also refuse symlinked parent directories such as the system temporary directory.
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        let code = sqlite3_open_v2(path, &opened, flags, nil)
        guard code == SQLITE_OK, let opened else {
            let message = opened.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite could not open the file."
            sqlite3_close(opened)
            throw SmithSQLiteError.unavailable(path: path, errno: nil, sqliteCode: code, message: message)
        }
        handle = opened
        sqlite3_busy_timeout(handle, 2_000)
        try execute("PRAGMA foreign_keys = ON")
        var url = URL(fileURLWithPath: path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    deinit {
        statements.values.forEach { sqlite3_finalize($0) }
        sqlite3_close(handle)
    }

    public func execute(_ sql: String) throws {
        var rawMessage: UnsafeMutablePointer<CChar>?
        defer { sqlite3_free(rawMessage) }
        let code = sqlite3_exec(handle, sql, nil, nil, &rawMessage)
        guard code == SQLITE_OK else {
            throw SmithSQLiteDatabase.translateError(
                code: code, database: handle, explicitMessage: rawMessage.map { String(cString: $0) }
            )
        }
    }

    public func run(_ sql: String, _ values: [SmithSQLiteValue] = []) throws {
        let statement = try bound(sql, values)
        defer { sqlite3_reset(statement) }
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW { code = sqlite3_step(statement) }
        guard code == SQLITE_DONE else { throw SmithSQLiteDatabase.translateError(code: code, database: handle) }
    }

    /// The first column of every row.
    public func integers(_ sql: String, _ values: [SmithSQLiteValue] = []) throws -> [Int64] {
        let statement = try bound(sql, values)
        defer { sqlite3_reset(statement) }
        var result: [Int64] = []
        while true {
            let code = sqlite3_step(statement)
            switch code {
            case SQLITE_ROW: result.append(sqlite3_column_int64(statement, 0))
            case SQLITE_DONE: return result
            default: throw SmithSQLiteDatabase.translateError(code: code, database: handle)
            }
        }
    }

    public func query<T>(
        _ sql: String,
        bindings: [SmithSQLiteValue] = [],
        map: (SmithSQLiteRow) throws -> T
    ) throws -> [T] {
        // Every row is copied out before `map` runs, so `map` may reuse this statement.
        try rows(sql, bindings).map(map)
    }

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func rows(_ sql: String, _ bindings: [SmithSQLiteValue]) throws -> [SmithSQLiteRow] {
        let statement = try bound(sql, bindings)
        defer { sqlite3_reset(statement) }
        let columnCount = sqlite3_column_count(statement)
        let columnNames = (0..<columnCount).map { index -> String in
            sqlite3_column_name(statement, index).map { String(cString: $0) } ?? ""
        }
        let columnIndices = SmithSQLiteRow.indexMap(for: columnNames)
        var result: [SmithSQLiteRow] = []
        while true {
            let code = sqlite3_step(statement)
            switch code {
            case SQLITE_ROW:
                result.append(SmithSQLiteRow(
                    columnNames: columnNames,
                    values: (0..<columnCount).map { SmithSQLiteConnection.copyColumnValue(statement, index: $0) },
                    columnIndices: columnIndices
                ))
            case SQLITE_DONE: return result
            default: throw SmithSQLiteDatabase.translateError(code: code, database: handle)
            }
        }
    }

    private func bound(_ sql: String, _ values: [SmithSQLiteValue]) throws -> OpaquePointer {
        let statement = try prepared(sql)
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        try SmithSQLiteConnection.bind(values, to: statement, handle: handle)
        return statement
    }

    private func prepared(_ sql: String) throws -> OpaquePointer {
        if let cached = statements[sql] { return cached }
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK, let statement else {
            sqlite3_finalize(statement)
            throw SmithSQLiteDatabase.translateError(code: code, database: handle)
        }
        statements[sql] = statement
        return statement
    }

    /// Creates missing parent directories `0700` and the file itself `0600`, refusing a symlink in its place.
    private static func prepareOwnerOnlyFile(at path: String) throws {
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw SmithSQLiteError.unavailable(
                path: path, errno: nil, sqliteCode: nil, message: "Could not create the database directory."
            )
        }
        let descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            let code = errno
            throw SmithSQLiteError.unavailable(
                path: path, errno: code, sqliteCode: nil, message: "Could not open the database file."
            )
        }
        close(descriptor)
        guard chmod(path, 0o600) == 0 else {
            let code = errno
            throw SmithSQLiteError.unavailable(
                path: path, errno: code, sqliteCode: nil, message: "Could not restrict the database file to its owner."
            )
        }
    }
}

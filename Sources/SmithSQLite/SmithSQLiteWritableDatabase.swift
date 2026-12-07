import Foundation
import SQLite3

/// Owner-only (`0600`, backup-excluded) read-write SQLite database for Cobblesmith-owned local indexes.
/// Apple's own application databases remain strictly behind read-only `SmithSQLiteDatabase` snapshots.
public final class SmithSQLiteWritableDatabase {
    public let path: String

    public init(path: String) throws {
        self.path = path
        throw SmithSQLiteError.unavailable(
            path: path,
            errno: nil,
            sqliteCode: SQLITE_MISUSE,
            message: "SmithSQLiteWritableDatabase pending Slice 5"
        )
    }

    public func execute(_ sql: String) throws {
        _ = sql
        throw SmithSQLiteError.unavailable(path: path, errno: nil, sqliteCode: SQLITE_MISUSE, message: "pending")
    }

    public func run(_ sql: String, _ values: [SmithSQLiteValue] = []) throws {
        _ = (sql, values)
        throw SmithSQLiteError.unavailable(path: path, errno: nil, sqliteCode: SQLITE_MISUSE, message: "pending")
    }

    public func integers(_ sql: String, _ values: [SmithSQLiteValue] = []) throws -> [Int64] {
        _ = (sql, values)
        throw SmithSQLiteError.unavailable(path: path, errno: nil, sqliteCode: SQLITE_MISUSE, message: "pending")
    }

    public func query<T>(
        _ sql: String,
        bindings: [SmithSQLiteValue] = [],
        map: (SmithSQLiteRow) throws -> T
    ) throws -> [T] {
        _ = (sql, bindings, map)
        throw SmithSQLiteError.unavailable(path: path, errno: nil, sqliteCode: SQLITE_MISUSE, message: "pending")
    }

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        _ = body
        throw SmithSQLiteError.unavailable(path: path, errno: nil, sqliteCode: SQLITE_MISUSE, message: "pending")
    }
}

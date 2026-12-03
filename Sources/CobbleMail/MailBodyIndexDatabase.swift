import Foundation
import SmithCore
import SmithSQLite
import SQLite3

enum MailBodyIndexError {
    static let notReady = SmithError(
        code: "mail_body_index_not_ready",
        message: "The local Mail body index does not cover the selected Mail Accounts yet.",
        remediation: "Run cobble mail index sync, then search again.", retrySafe: true
    )
    static let unavailable = SmithError(
        code: "mail_body_index_unavailable", message: "The local Mail body index could not be updated.",
        remediation: "Run cobble mail index rebuild.", retrySafe: true
    )
}

/// The only read-write SQLite connection in CobbleMail. It opens the Cobblesmith-owned body index and
/// nothing else. Mail's own stores stay behind the read-only `SmithSQLite` snapshots.
final class MailBodyIndexDatabase {
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private let handle: OpaquePointer
    private var statements: [String: OpaquePointer] = [:]

    init(path: String) throws {
        var opened: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(path, &opened, flags, nil) == SQLITE_OK, let opened else {
            sqlite3_close(opened)
            throw MailBodyIndexError.unavailable
        }
        handle = opened
        sqlite3_busy_timeout(handle, 2_000)
    }

    deinit {
        statements.values.forEach { sqlite3_finalize($0) }
        sqlite3_close(handle)
    }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw MailBodyIndexError.unavailable }
    }

    func run(_ sql: String, _ values: [SmithSQLiteValue] = []) throws {
        let statement = try bound(sql, values)
        defer { sqlite3_reset(statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw MailBodyIndexError.unavailable }
    }

    /// The first column of every row.
    func integers(_ sql: String, _ values: [SmithSQLiteValue] = []) throws -> [Int64] {
        let statement = try bound(sql, values)
        defer { sqlite3_reset(statement) }
        var result: [Int64] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: result.append(sqlite3_column_int64(statement, 0))
            case SQLITE_DONE: return result
            default: throw MailBodyIndexError.unavailable
            }
        }
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func bound(_ sql: String, _ values: [SmithSQLiteValue]) throws -> OpaquePointer {
        let statement = try prepared(sql)
        sqlite3_clear_bindings(statement)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32
            switch value {
            case let .integer(number): code = sqlite3_bind_int64(statement, index, number)
            case let .text(text): code = sqlite3_bind_text(statement, index, text, -1, Self.transient)
            case .null: code = sqlite3_bind_null(statement, index)
            case .real, .blob: code = SQLITE_MISUSE
            }
            guard code == SQLITE_OK else { throw MailBodyIndexError.unavailable }
        }
        return statement
    }

    private func prepared(_ sql: String) throws -> OpaquePointer {
        if let cached = statements[sql] { return cached }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            sqlite3_finalize(statement)
            throw MailBodyIndexError.unavailable
        }
        statements[sql] = statement
        return statement
    }
}

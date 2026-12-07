import Foundation
import SmithCore
import SmithSQLite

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

/// The only read-write SQLite connection in CobbleMail. It opens the Cobblesmith-owned body index through the
/// shared `SmithSQLiteWritableDatabase` and nothing else. Mail's own stores stay behind the read-only
/// `SmithSQLite` snapshots.
final class MailBodyIndexDatabase {
    private let database: SmithSQLiteWritableDatabase

    init(path: String) throws {
        database = try Self.translating { try SmithSQLiteWritableDatabase(path: path) }
    }

    func execute(_ sql: String) throws {
        try Self.translating { try database.execute(sql) }
    }

    func run(_ sql: String, _ values: [SmithSQLiteValue] = []) throws {
        try Self.translating { try database.run(sql, values) }
    }

    /// The first column of every row.
    func integers(_ sql: String, _ values: [SmithSQLiteValue] = []) throws -> [Int64] {
        try Self.translating { try database.integers(sql, values) }
    }

    func transaction(_ body: () throws -> Void) throws {
        try Self.translating { try database.transaction(body) }
    }

    /// Any SQLite failure on the index reads as the index being unavailable; other errors pass through.
    private static func translating<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch is SmithSQLiteError {
            throw MailBodyIndexError.unavailable
        }
    }
}

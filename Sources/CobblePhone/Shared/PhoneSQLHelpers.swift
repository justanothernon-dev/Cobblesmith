import Foundation
import SmithSQLite

/// SQL predicates shared by Call History and Voicemail queries.
enum PhoneSQLHelpers {
    // swiftlint:disable function_parameter_count
    /// Appends the `since` / `before` window and the newest-first `(date, Z_PK)` keyset cursor.
    /// `dateColumn` is a table-qualified column such as `c.ZDATE`.
    static func appendDateAndCursorClauses(
        dateColumn: String, since: Date?, before: Date?, cursor: PhoneCursor?,
        clauses: inout [String], bindings: inout [SmithSQLiteValue]
    ) {
        if let since {
            clauses.append("\(dateColumn) >= ?")
            bindings.append(.real(since.timeIntervalSinceReferenceDate))
        }
        if let before {
            clauses.append("\(dateColumn) < ?")
            bindings.append(.real(before.timeIntervalSinceReferenceDate))
        }
        if let cursor {
            let table = dateColumn.prefix { $0 != "." }
            let date = "COALESCE(\(dateColumn), 0.0)"
            clauses.append("(\(date) < ? OR (\(date) = ? AND \(table).Z_PK < ?))")
            bindings += [.real(cursor.rawTimestamp), .real(cursor.rawTimestamp), .integer(cursor.rowPK)]
        }
    }
    // swiftlint:enable function_parameter_count
}

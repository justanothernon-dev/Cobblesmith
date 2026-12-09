import Foundation
import SmithCore
import SmithSQLite

// Read-only access is provided by SmithSQLite (adapted from apple-pim, MIT License, Copyright (c) 2025 Omar Shahine).
final class RemindersSQLiteDatabase {
    private static let policy = SmithSQLitePolicy(
        busyTimeoutMilliseconds: 1_000, maxBusyRetries: 2, retryBackoffMilliseconds: 50
    )
    private static let schemaStatus: Int32 = 17

    private let connection: SmithSQLiteConnection
    private let trace: ((String) -> Void)?

    private init(connection: SmithSQLiteConnection, trace: ((String) -> Void)?) {
        self.connection = connection
        self.trace = trace
    }

    /// `trace` receives each SQL statement before it runs, so tests can check which rows a read asks for.
    static func withSnapshot<T>(
        url: URL, trace: ((String) -> Void)? = nil, _ body: (RemindersSQLiteDatabase) throws -> T
    ) throws -> T {
        do {
            return try SmithSQLiteDatabase.withSnapshot(at: url.path, policy: policy) {
                try body(Self(connection: $0, trace: trace))
            }
        } catch let error as SmithSQLiteError {
            throw translate(error)
        }
    }

    @discardableResult
    func query(_ sql: String, bindings: [SmithSQLiteValue] = []) throws -> [SmithSQLiteRow] {
        trace?(sql)
        return try connection.query(sql, bindings: bindings) { $0 }
    }

    func columns(_ table: String) throws -> Set<String> {
        try connection.columns(in: table)
    }

    /// Live rows of `table`, optionally narrowed by `filter`, a SQL condition whose `?` placeholders take `bindings`.
    func rows(
        _ table: String, fields: [String], filter: String? = nil, bindings: [SmithSQLiteValue] = [],
        orderBy: [String] = ["Z_PK"], required: Bool = false
    ) throws -> [SmithSQLiteRow] {
        let available = try columns(table)
        guard !available.isEmpty else {
            if required { throw Self.failure(Self.schemaStatus) }
            return []
        }
        let selected = fields.filter(available.contains)
        guard !selected.isEmpty else { return [] }
        var conditions = available.contains("ZMARKEDFORDELETION") ? ["COALESCE(ZMARKEDFORDELETION, 0) = 0"] : []
        if let filter { conditions.append("(\(filter))") }
        let clause = conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator: " AND ")
        let order = orderBy.filter(available.contains).joined(separator: ", ")
        let ordering = order.isEmpty ? "" : " ORDER BY \(order)"
        return try query("SELECT \(selected.joined(separator: ", ")) FROM \(table)\(clause)\(ordering)",
                         bindings: bindings)
    }

    /// `count` comma-separated `?` placeholders for an `IN (...)` list.
    static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }

    func entityIDs() throws -> [Int64: String] {
        var entities: [Int64: String] = [:]
        for row in try query("SELECT Z_ENT, Z_NAME FROM Z_PRIMARYKEY") {
            if let identifier = row.int64("Z_ENT") { entities[identifier] = row.string("Z_NAME") }
        }
        return entities
    }

    private static func translate(_ error: SmithSQLiteError) -> SmithError {
        switch error {
        case let .permissionDenied(_, sqliteCode):
            failure(sqliteCode ?? 0, accessDenied: true)
        case let .busy(code, _), let .readOnlyViolation(code, _), let .queryFailed(code, _):
            failure(code)
        case let .unavailable(_, _, code, _):
            failure(code ?? 0)
        case .notFound, .notReadOnly:
            failure(0)
        }
    }

    private static func failure(_ status: Int32, accessDenied: Bool = false) -> SmithError {
        SmithError(
            code: accessDenied ? "reminders_store_access_denied" : "reminders_store_unreadable",
            message: "Could not read a Reminders store (SQLite status \(status)).",
            exitCode: accessDenied ? .permissionOrGuardBlocked : .runtimeOrUncertainFailure
        )
    }
}

/// Reminders-specific accessors over the typed `SmithSQLiteRow`.
extension SmithSQLiteRow {
    var key: Int64? { int64("Z_PK") }
    var entityID: Int64? { int64("Z_ENT") }
    var uuid: String? { uuid("ZCKIDENTIFIER") }

    func uuid(_ column: String) -> String? {
        string(column).flatMap(RemindersIdentifier.normalizeUUID)
    }

    /// True only for a nonzero integer column.
    func flag(_ column: String) -> Bool {
        (int64(column) ?? 0) != 0
    }

    /// Decodes JSON stored as either a blob or text.
    func json<Value: Decodable>(_ column: String, as type: Value.Type) -> Value? {
        data(column).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}

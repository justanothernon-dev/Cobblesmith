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
    func query(_ sql: String, bindings: [SmithSQLiteValue] = []) throws -> [RemindersSQLiteRow] {
        trace?(sql)
        return try connection.query(sql, bindings: bindings) { row in
            var values: [String: RemindersSQLiteValue] = [:]
            for (index, name) in row.columnNames.enumerated() {
                switch row.value(at: index) {
                case .null: values[name] = nil
                case let .integer(number): values[name] = .integer(number)
                case let .real(number): values[name] = .real(number)
                case let .text(text): values[name] = .text(text)
                case let .blob(bytes): values[name] = .blob(bytes)
                }
            }
            return RemindersSQLiteRow(values: values)
        }
    }

    func columns(_ table: String) throws -> Set<String> {
        try connection.columns(in: table)
    }

    /// Live rows of `table`, optionally narrowed by `filter`, a SQL condition whose `?` placeholders take `bindings`.
    func rows(
        _ table: String, fields: [String], filter: String? = nil, bindings: [SmithSQLiteValue] = [],
        orderBy: [String] = ["Z_PK"], required: Bool = false
    ) throws -> [RemindersSQLiteRow] {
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
            if let identifier = row.integer("Z_ENT") { entities[identifier] = row.text("Z_NAME") }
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

enum RemindersSQLiteValue {
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

struct RemindersSQLiteRow {
    let values: [String: RemindersSQLiteValue]

    var key: Int64? { integer("Z_PK") }
    var entityID: Int64? { integer("Z_ENT") }
    var uuid: String? { uuid("ZCKIDENTIFIER") }

    func uuid(_ column: String) -> String? {
        text(column).flatMap(RemindersIdentifier.normalizeUUID)
    }

    func text(_ column: String) -> String? {
        guard case let .text(value) = values[column] else { return nil }
        return value
    }

    func integer(_ column: String) -> Int64? {
        guard case let .integer(value) = values[column] else { return nil }
        return value
    }

    func number(_ column: String) -> Double? {
        switch values[column] {
        case let .integer(value): Double(value)
        case let .real(value): value
        default: nil
        }
    }

    func flag(_ column: String) -> Bool {
        (integer(column) ?? 0) != 0
    }

    func data(_ column: String) -> Data? {
        switch values[column] {
        case let .blob(value): value
        case let .text(value): Data(value.utf8)
        default: nil
        }
    }

    func json<Value: Decodable>(_ column: String, as type: Value.Type) -> Value? {
        data(column).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}

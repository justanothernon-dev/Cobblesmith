import Foundation
import GrannyCore
import SQLite3

// Read-only connection and schema discovery adapted from apple-pim (MIT License).
// Copyright (c) 2025 Omar Shahine.
final class RemindersSQLiteDatabase {
    private let connection: OpaquePointer
    private var schema: [String: Set<String>] = [:]

    init(url: URL) throws {
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil)
        let posixErr = errno
        guard status == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            let accessDenied = status == SQLITE_PERM
                || (status == SQLITE_CANTOPEN && (posixErr == EPERM || posixErr == EACCES))
            throw Self.failure(status, accessDenied: accessDenied)
        }
        connection = handle
        sqlite3_busy_timeout(handle, 1_000)
        try query("PRAGMA query_only = 1")
        try query("BEGIN")
    }

    deinit {
        sqlite3_close(connection)
    }

    @discardableResult
    func query(_ sql: String) throws -> [RemindersSQLiteRow] {
        var prepared: OpaquePointer?
        let status = sqlite3_prepare_v2(connection, sql, -1, &prepared, nil)
        guard status == SQLITE_OK, let statement = prepared else { throw Self.failure(status) }
        defer { sqlite3_finalize(statement) }
        let indices = 0..<sqlite3_column_count(statement)
        let names = indices.map { String(cString: sqlite3_column_name(statement, $0)) }
        var rows: [RemindersSQLiteRow] = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            var values: [String: RemindersSQLiteValue] = [:]
            for index in indices {
                values[names[Int(index)]] = Self.value(statement, index)
            }
            rows.append(RemindersSQLiteRow(values: values))
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE else { throw Self.failure(step) }
        return rows
    }

    private static func value(_ statement: OpaquePointer, _ index: Int32) -> RemindersSQLiteValue? {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER: .integer(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT: .real(sqlite3_column_double(statement, index))
        case SQLITE_TEXT: sqlite3_column_text(statement, index).map { .text(String(cString: $0)) }
        case SQLITE_BLOB: sqlite3_column_blob(statement, index).map {
            .blob(Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, index))))
        }
        default: nil
        }
    }

    func columns(_ table: String) throws -> Set<String> {
        if let cached = schema[table] { return cached }
        let columns = Set(try query("SELECT name FROM pragma_table_info('\(table)')").compactMap { $0.text("name") })
        schema[table] = columns
        return columns
    }

    func rows(
        _ table: String, fields: [String], orderBy: [String] = ["Z_PK"], required: Bool = false
    ) throws -> [RemindersSQLiteRow] {
        let available = try columns(table)
        guard !available.isEmpty else {
            if required { throw Self.failure(SQLITE_SCHEMA) }
            return []
        }
        let selected = fields.filter(available.contains)
        guard !selected.isEmpty else { return [] }
        let live = available.contains("ZMARKEDFORDELETION") ? " WHERE COALESCE(ZMARKEDFORDELETION, 0) = 0" : ""
        let order = orderBy.filter(available.contains).joined(separator: ", ")
        let ordering = order.isEmpty ? "" : " ORDER BY \(order)"
        return try query("SELECT \(selected.joined(separator: ", ")) FROM \(table)\(live)\(ordering)")
    }

    func entityIDs() throws -> [Int64: String] {
        var entities: [Int64: String] = [:]
        for row in try query("SELECT Z_ENT, Z_NAME FROM Z_PRIMARYKEY") {
            if let identifier = row.integer("Z_ENT") { entities[identifier] = row.text("Z_NAME") }
        }
        return entities
    }

    private static func failure(_ status: Int32, accessDenied: Bool = false) -> GrannyError {
        GrannyError(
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

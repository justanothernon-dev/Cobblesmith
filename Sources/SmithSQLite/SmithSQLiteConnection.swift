// Read-only SQLite statement execution and schema inspection adapted from:
// - LadderKit (tijs/ladder, Apache-2.0, Copyright 2025 Tijs Teulings), modified for Cobblesmith.
// - omarshahine/apple-pim (MIT License, Copyright (c) 2025 Omar Shahine).

import Foundation
import SQLite3

/// Scoped read-only SQLite connection bound to a consistent snapshot.
public final class SmithSQLiteConnection {
    private static let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private var rawHandle: OpaquePointer?
    private var cachedColumns: [String: Set<String>] = [:]

    init(handle: OpaquePointer) {
        self.rawHandle = handle
    }

    func invalidate() {
        rawHandle = nil
    }

    private func requireHandle() throws -> OpaquePointer {
        guard let rawHandle else {
            throw SmithSQLiteError.unavailable(
                path: "",
                errno: nil,
                sqliteCode: SQLITE_MISUSE,
                message: "SQLite snapshot connection has already closed."
            )
        }
        return rawHandle
    }

    public var isDatabaseReadOnly: Bool {
        guard let rawHandle else { return false }
        return sqlite3_db_readonly(rawHandle, "main") == 1
    }

    public var isQueryOnly: Bool {
        get throws {
            let values = try query("PRAGMA query_only;") { $0.int64(at: 0) ?? 0 }
            return values.first.map { $0 != 0 } ?? false
        }
    }

    public func query<T>(
        _ sql: String,
        bindings: [SmithSQLiteValue] = [],
        map: (SmithSQLiteRow) throws -> T
    ) throws -> [T] {
        var results: [T] = []
        try forEachRow(sql, bindings: bindings) { row in
            results.append(try map(row))
        }
        return results
    }

    public func forEachRow(
        _ sql: String,
        bindings: [SmithSQLiteValue] = [],
        _ visit: (SmithSQLiteRow) throws -> Void
    ) throws {
        let handle = try requireHandle()
        var statement: OpaquePointer?
        let prepareCode = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard prepareCode == SQLITE_OK, let statement else {
            throw SmithSQLiteDatabase.translateError(code: prepareCode, database: handle)
        }

        try bind(bindings, to: statement, handle: handle)

        let columnCount = sqlite3_column_count(statement)
        let columnNames = (0..<columnCount).map { index -> String in
            guard let rawName = sqlite3_column_name(statement, index) else { return "" }
            return String(cString: rawName)
        }
        let columnIndices = SmithSQLiteRow.indexMap(for: columnNames)

        while true {
            let stepCode = sqlite3_step(statement)
            switch stepCode {
            case SQLITE_ROW:
                let values = (0..<columnCount).map { Self.copyColumnValue(statement, index: $0) }
                let row = SmithSQLiteRow(
                    columnNames: columnNames,
                    values: values,
                    columnIndices: columnIndices
                )
                try visit(row)
            case SQLITE_DONE:
                return
            default:
                throw SmithSQLiteDatabase.translateError(code: stepCode, database: handle)
            }
        }
    }

    public func execute(_ sql: String) throws {
        let handle = try requireHandle()
        var rawMessage: UnsafeMutablePointer<CChar>?
        defer { sqlite3_free(rawMessage) }
        let code = sqlite3_exec(handle, sql, nil, nil, &rawMessage)
        guard code == SQLITE_OK else {
            let message = rawMessage.map { String(cString: $0) }
            throw SmithSQLiteDatabase.translateError(
                code: code,
                database: handle,
                explicitMessage: message
            )
        }
    }

    public func columns(in table: String) throws -> Set<String> {
        _ = try requireHandle()
        if let cached = cachedColumns[table] {
            return cached
        }
        let names = try query(
            "SELECT name FROM pragma_table_xinfo(?)",
            bindings: [.text(table)]
        ) { $0.string("name") }
        let columnSet = Set(names.compactMap { $0 })
        cachedColumns[table] = columnSet
        return columnSet
    }

    public func tables() throws -> Set<String> {
        let names = try query(
            "SELECT name FROM sqlite_schema WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"
        ) { $0.string("name") }
        return Set(names.compactMap { $0 })
    }

    public func withDeterministicStringPredicate<T>(
        named name: String,
        match: @escaping (String) -> Bool,
        _ body: () throws -> T
    ) throws -> T {
        let handle = try requireHandle()
        let box = StringPredicateBox(match)
        let pointer = Unmanaged.passRetained(box).toOpaque()
        let status = sqlite3_create_function_v2(
            handle,
            name,
            1,
            SQLITE_UTF8 | SQLITE_DETERMINISTIC,
            pointer,
            { context, _, arguments in
                guard let userData = sqlite3_user_data(context),
                      let rawText = sqlite3_value_text(arguments?[0]) else {
                    sqlite3_result_int(context, 0)
                    return
                }
                let box = Unmanaged<StringPredicateBox>.fromOpaque(userData).takeUnretainedValue()
                sqlite3_result_int(context, box.match(String(cString: rawText)) ? 1 : 0)
            },
            nil,
            nil,
            { userData in
                guard let userData else { return }
                Unmanaged<StringPredicateBox>.fromOpaque(userData).release()
            }
        )
        guard status == SQLITE_OK else {
            throw SmithSQLiteDatabase.translateError(code: status, database: handle)
        }
        defer {
            if let current = rawHandle {
                _ = sqlite3_create_function_v2(current, name, 1, SQLITE_UTF8, nil, nil, nil, nil, nil)
            }
        }
        return try body()
    }

    private final class StringPredicateBox {
        let match: (String) -> Bool
        init(_ match: @escaping (String) -> Bool) { self.match = match }
    }

    func rollbackIfActive() {
        guard let handle = rawHandle else { return }
        if sqlite3_get_autocommit(handle) == 0 {
            _ = sqlite3_exec(handle, "ROLLBACK;", nil, nil, nil)
        }
    }

    func commitIfActive() throws {
        guard let handle = rawHandle else { return }
        if sqlite3_get_autocommit(handle) == 0 {
            try execute("COMMIT;")
        }
    }

    private func bind(
        _ bindings: [SmithSQLiteValue],
        to statement: OpaquePointer,
        handle: OpaquePointer
    ) throws {
        for (offset, value) in bindings.enumerated() {
            let position = Int32(offset + 1)
            let code: Int32
            switch value {
            case .null:
                code = sqlite3_bind_null(statement, position)
            case let .integer(number):
                code = sqlite3_bind_int64(statement, position, number)
            case let .real(number):
                code = sqlite3_bind_double(statement, position, number)
            case let .text(text):
                code = sqlite3_bind_text(
                    statement, position, text, Int32(text.utf8.count), Self.transientDestructor
                )
            case let .blob(data):
                if data.isEmpty {
                    code = sqlite3_bind_zeroblob(statement, position, 0)
                } else {
                    code = data.withUnsafeBytes { buffer in
                        sqlite3_bind_blob(
                            statement, position, buffer.baseAddress, Int32(buffer.count), Self.transientDestructor
                        )
                    }
                }
            }
            guard code == SQLITE_OK else {
                throw SmithSQLiteDatabase.translateError(code: code, database: handle)
            }
        }
    }

    private static func copyColumnValue(_ statement: OpaquePointer, index: Int32) -> SmithSQLiteValue {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(statement, index))
        case SQLITE_TEXT:
            let byteCount = Int(sqlite3_column_bytes(statement, index))
            guard byteCount > 0, let pointer = sqlite3_column_text(statement, index) else {
                return .text("")
            }
            let buffer = UnsafeBufferPointer(start: pointer, count: byteCount)
            return .text(String(bytes: buffer, encoding: .utf8) ?? "")
        case SQLITE_BLOB:
            let byteCount = Int(sqlite3_column_bytes(statement, index))
            guard byteCount > 0, let pointer = sqlite3_column_blob(statement, index) else {
                return .blob(Data())
            }
            return .blob(Data(bytes: pointer, count: byteCount))
        default:
            return .null
        }
    }
}

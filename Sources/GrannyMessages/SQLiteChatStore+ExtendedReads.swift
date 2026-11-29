import Foundation
import SQLite3

struct IndexedSearchRow: Sendable, Equatable {
    let messageGuid: String
    let conversationGuid: String
    let rowId: Int64
}

struct IndexedSearchBatch: Sendable, Equatable {
    let rows: [IndexedSearchRow]
    /// True when the raw SQL query reached its row limit (before multi-chat deduplication).
    let hitLimit: Bool
}

extension SQLiteChatStore: MessagesExtendedReadStore {
    public func conversationGuids(matchingHandles handles: Set<String>) throws -> [String] {
        guard !handles.isEmpty else { return [] }
        return try withReadOnlyDatabase { database in
            let sql = """
                SELECT DISTINCT chat.guid
                FROM handle
                JOIN chat_handle_join ON chat_handle_join.handle_id = handle.ROWID
                JOIN chat ON chat.ROWID = chat_handle_join.chat_id
                WHERE granny_matches_handle(handle.id)
                ORDER BY chat.ROWID DESC
                """
            return try Self.guids(database, sql: sql, handles: handles)
        }
    }

    public func indexedMessageGuids(matching filter: IndexedSearchFilter) throws -> [String]? {
        guard filter.hasMetadata else { return nil }
        guard filter.senderHandles?.isEmpty != true else { return [] }
        let guids = try withReadOnlyDatabase { database in
            let legacy = try Self.hasLegacySecondDates(database)
            let query = MessageMetadataQuery(filter, selecting: .messageGuids, useLegacyNormalization: legacy)
            return try Self.guids(database, sql: query.sql, bindings: query.bindings, handles: filter.senderHandles)
        }
        var seen = Set<String>()
        return guids.filter { seen.insert($0).inserted }
    }

    /// Returns `(messageGuid, conversationGuid, rowId)` ordered newest-first using index-friendly predicates.
    func indexedSearchRows(matching filter: IndexedSearchFilter, limit: Int? = nil) throws -> IndexedSearchBatch {
        guard filter.senderHandles?.isEmpty != true else { return IndexedSearchBatch(rows: [], hitLimit: false) }
        return try withReadOnlyDatabase { database in
            let legacy = try Self.hasLegacySecondDates(database)
            let query = MessageMetadataQuery(
                filter, selecting: .searchRows(limit: limit), useLegacyNormalization: legacy
            )
            return try Self.withHandleMatcher(database, handles: filter.senderHandles) {
                let statement = try Self.prepare(database, sql: query.sql)
                defer { sqlite3_finalize(statement) }
                for (offset, binding) in query.bindings.enumerated() {
                    guard binding.bind(to: statement, at: Int32(offset + 1)) == SQLITE_OK else {
                        throw Self.queryError(database, context: "bind indexed search filter")
                    }
                }
                var rows: [IndexedSearchRow] = []
                var rawRowCount = 0
                var seen = Set<String>()
                var status = sqlite3_step(statement)
                while status == SQLITE_ROW {
                    rawRowCount += 1
                    if let msgPtr = sqlite3_column_text(statement, 0),
                       let chatPtr = sqlite3_column_text(statement, 1) {
                        let msgGuid = String(cString: msgPtr)
                        if seen.insert(msgGuid).inserted {
                            rows.append(IndexedSearchRow(
                                messageGuid: msgGuid,
                                conversationGuid: String(cString: chatPtr),
                                rowId: sqlite3_column_int64(statement, 2)
                            ))
                        }
                    }
                    status = sqlite3_step(statement)
                }
                guard status == SQLITE_DONE else {
                    throw Self.queryError(database, context: "read indexed search rows")
                }
                let hitLimit = limit.map { rawRowCount >= $0 } ?? false
                return IndexedSearchBatch(rows: rows, hitLimit: hitLimit)
            }
        }
    }

    // Beeper's history cursor is date-only. Recover rows tied at the bottom of a full page.
    func messageGuids(conversationID: String, rawDate: Int64) throws -> [String] {
        try withReadOnlyDatabase { database in
            let sql = """
                SELECT message.guid FROM chat
                JOIN chat_message_join ON chat_message_join.chat_id = chat.ROWID
                JOIN message ON message.ROWID = chat_message_join.message_id
                WHERE chat.guid = ? AND chat_message_join.message_date = ?
                ORDER BY message.ROWID DESC
                """
            return try Self.guids(database, sql: sql, bindings: [.text(conversationID), .integer(rawDate)])
        }
    }

    /// Instant O(1) index probe on `message_idx_date` to see if legacy Cocoa-second rows exist.
    private static func hasLegacySecondDates(_ database: OpaquePointer) throws -> Bool {
        let threshold = MessagesFormatting.cocoaSecondsThreshold
        let sql = "SELECT 1 FROM message WHERE date BETWEEN ? AND ? AND date != 0 LIMIT 1"
        let statement = try prepare(database, sql: sql)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, -threshold)
        sqlite3_bind_int64(statement, 2, threshold)
        let status = sqlite3_step(statement)
        if status == SQLITE_ROW { return true }
        guard status == SQLITE_DONE else { throw queryError(database, context: "probe date scale") }
        return false
    }

    private static func guids(
        _ database: OpaquePointer,
        sql: String,
        bindings: [SQLBinding] = [],
        handles: Set<String>? = nil
    ) throws -> [String] {
        try withHandleMatcher(database, handles: handles) {
            let statement = try prepare(database, sql: sql)
            defer { sqlite3_finalize(statement) }
            for (offset, binding) in bindings.enumerated() {
                guard binding.bind(to: statement, at: Int32(offset + 1)) == SQLITE_OK else {
                    throw queryError(database, context: "bind metadata filter")
                }
            }
            var guids: [String] = []
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                if let guid = sqlite3_column_text(statement, 0) {
                    guids.append(String(cString: guid))
                }
                status = sqlite3_step(statement)
            }
            guard status == SQLITE_DONE else { throw queryError(database, context: "read indexed rows") }
            return guids
        }
    }

    private static func withHandleMatcher<Result>(
        _ database: OpaquePointer,
        handles: Set<String>?,
        _ body: () throws -> Result
    ) throws -> Result {
        guard let handles else { return try body() }
        let keys = NSSet(set: Set(handles.flatMap(MessagesHandle.keys)))
        let data = Unmanaged.passUnretained(keys).toOpaque()
        let status = sqlite3_create_function_v2(
            database, "granny_matches_handle", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, data,
            { context, _, arguments in
                guard let data = sqlite3_user_data(context),
                      let raw = sqlite3_value_text(arguments?[0]) else { return }
                let keys = Unmanaged<NSSet>.fromOpaque(data).takeUnretainedValue()
                let matches = MessagesHandle.keys(String(cString: raw)).contains { keys.contains($0) }
                sqlite3_result_int(context, matches ? 1 : 0)
            }, nil, nil, nil
        )
        guard status == SQLITE_OK else { throw queryError(database, context: "register Handle matcher") }
        defer {
            sqlite3_create_function_v2(
                database, "granny_matches_handle", 1, SQLITE_UTF8, nil, nil, nil, nil, nil
            )
        }
        return try withExtendedLifetime(keys, body)
    }
}

private enum SQLBinding {
    case text(String)
    case integer(Int64)
    case real(Double)

    func bind(to statement: OpaquePointer, at index: Int32) -> Int32 {
        switch self {
        case .text(let value): sqlite3_bind_text(statement, index, value, -1, SQLiteChatStore.transientDestructor)
        case .integer(let value): sqlite3_bind_int64(statement, index, value)
        case .real(let value): sqlite3_bind_double(statement, index, value)
        }
    }
}

private struct MessageMetadataQuery {
    enum Selection {
        case messageGuids
        case searchRows(limit: Int?)
    }

    private static let secondsThreshold = MessagesFormatting.cocoaSecondsThreshold
    private static let legacyDate = """
        (CASE WHEN message.date BETWEEN -\(secondsThreshold) AND \(secondsThreshold)
              THEN message.date * 1000000000 ELSE message.date END)
        """

    let sql: String
    let bindings: [SQLBinding]

    init(_ filter: IndexedSearchFilter, selecting: Selection, useLegacyNormalization: Bool) {
        var conditions = ["message.guid IS NOT NULL"]
        var bindings: [SQLBinding] = []
        Self.appendCoreConditions(filter, into: &conditions, bindings: &bindings)
        Self.appendDateConditions(filter, legacy: useLegacyNormalization, into: &conditions, bindings: &bindings)
        self.bindings = bindings
        let orderColumn = useLegacyNormalization ? Self.legacyDate : "message.date"
        let columns: String
        let limitClause: String
        switch selecting {
        case .messageGuids:
            columns = "message.guid"
            limitClause = ""
        case .searchRows(let limit):
            columns = "message.guid, chat.guid, message.ROWID"
            limitClause = limit.map { " LIMIT \($0)" } ?? ""
        }
        sql = """
            SELECT \(columns)
            FROM message
            JOIN chat_message_join ON chat_message_join.message_id = message.ROWID
            JOIN chat ON chat.ROWID = chat_message_join.chat_id
            WHERE \(conditions.joined(separator: " AND "))
            ORDER BY \(orderColumn) DESC, message.ROWID DESC\(limitClause)
            """
    }

    private static func appendCoreConditions(
        _ filter: IndexedSearchFilter, into conditions: inout [String], bindings: inout [SQLBinding]
    ) {
        if let guid = filter.conversationGuid {
            conditions.append("chat.guid = ?")
            bindings.append(.text(guid))
        }
        if filter.senderHandles != nil {
            conditions.append("message.handle_id IN (SELECT ROWID FROM handle WHERE granny_matches_handle(id))")
        }
        if let fromMe = filter.fromMe {
            conditions.append("message.is_from_me = ?")
            bindings.append(.integer(fromMe ? 1 : 0))
        }
        if filter.mediaOnly {
            conditions.append("message.cache_has_attachments = 1")
        }
    }

    private static func appendDateConditions(
        _ filter: IndexedSearchFilter, legacy: Bool, into conditions: inout [String], bindings: inout [SQLBinding]
    ) {
        if let since = filter.since {
            if legacy {
                conditions.append("\(legacyDate) / 1000000000.0 >= ?")
                bindings.append(.real(since.timeIntervalSinceReferenceDate))
            } else {
                conditions.append("message.date >= ?")
                bindings.append(.integer(cocoaNanoseconds(since, rounding: .down)))
            }
        }
        if let before = filter.before {
            if legacy {
                conditions.append("\(legacyDate) / 1000000000.0 <= ?")
                bindings.append(.real(before.timeIntervalSinceReferenceDate))
            } else {
                conditions.append("message.date <= ?")
                bindings.append(.integer(cocoaNanoseconds(before, rounding: .up)))
            }
        }
    }

    private static func cocoaNanoseconds(_ date: Date, rounding: FloatingPointRoundingRule) -> Int64 {
        MessagesFormatting.cocoaNanoseconds(date, rounding: rounding)
    }
}

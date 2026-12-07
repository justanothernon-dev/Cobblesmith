import Foundation
import SmithSQLite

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
        return try withReadOnlyDatabase { connection in
            let sql = """
                SELECT DISTINCT chat.guid
                FROM handle
                JOIN chat_handle_join ON chat_handle_join.handle_id = handle.ROWID
                JOIN chat ON chat.ROWID = chat_handle_join.chat_id
                WHERE cobble_matches_handle(handle.id)
                ORDER BY chat.ROWID DESC
                """
            return try Self.guids(connection, sql: sql, handles: handles)
        }
    }

    public func indexedConversationGuids(matching filter: IndexedSearchFilter) throws -> Set<String>? {
        Set(try indexedSearchRows(matching: filter).rows.map(\.conversationGuid))
    }

    public func indexedMessageGuids(matching filter: IndexedSearchFilter) throws -> [String]? {
        guard filter.hasMetadata else { return nil }
        guard filter.senderHandles?.isEmpty != true else { return [] }
        let guids = try withReadOnlyDatabase { connection in
            let legacy = try Self.hasLegacySecondDates(connection)
            let query = MessageMetadataQuery(filter, selecting: .messageGuids, useLegacyNormalization: legacy)
            return try Self.guids(connection, sql: query.sql, bindings: query.bindings, handles: filter.senderHandles)
        }
        var seen = Set<String>()
        return guids.filter { seen.insert($0).inserted }
    }

    /// Returns `(messageGuid, conversationGuid, rowId)` ordered newest-first using index-friendly predicates.
    func indexedSearchRows(matching filter: IndexedSearchFilter, limit: Int? = nil) throws -> IndexedSearchBatch {
        guard filter.senderHandles?.isEmpty != true else { return IndexedSearchBatch(rows: [], hitLimit: false) }
        return try withReadOnlyDatabase { connection in
            let legacy = try Self.hasLegacySecondDates(connection)
            let query = MessageMetadataQuery(
                filter, selecting: .searchRows(limit: limit), useLegacyNormalization: legacy
            )
            return try Self.withHandleMatcher(connection, handles: filter.senderHandles) {
                var rows: [IndexedSearchRow] = []
                var rawRowCount = 0
                var seen = Set<String>()
                try connection.forEachRow(query.sql, bindings: query.bindings) { row in
                    rawRowCount += 1
                    guard let messageGuid = row.string(at: 0),
                          let conversationGuid = row.string(at: 1),
                          let rowId = row.int64(at: 2),
                          seen.insert(messageGuid).inserted else { return }
                    rows.append(IndexedSearchRow(
                        messageGuid: messageGuid, conversationGuid: conversationGuid, rowId: rowId
                    ))
                }
                let hitLimit = limit.map { rawRowCount >= $0 } ?? false
                return IndexedSearchBatch(rows: rows, hitLimit: hitLimit)
            }
        }
    }

    // Beeper's history cursor is date-only. Recover rows tied at the bottom of a full page.
    func messageGuids(conversationID: String, rawDate: Int64) throws -> [String] {
        try withReadOnlyDatabase { connection in
            let sql = """
                SELECT message.guid FROM chat
                JOIN chat_message_join ON chat_message_join.chat_id = chat.ROWID
                JOIN message ON message.ROWID = chat_message_join.message_id
                WHERE chat.guid = ? AND chat_message_join.message_date = ?
                ORDER BY message.ROWID DESC
                """
            return try Self.guids(connection, sql: sql, bindings: [.text(conversationID), .integer(rawDate)])
        }
    }

    /// Edits use Apple's edit-date index. Since retractions have no date index, probe
    /// the target Conversation's metadata or read retractions once for an unscoped catch-up.
    func historyChanges(
        since: Date,
        before: Date? = nil,
        conversationID: String? = nil
    ) throws -> [String: [String: Date]] {
        let cutoff = max(1, MessagesFormatting.cocoaNanoseconds(since, rounding: .down))
        let upperCutoff = before.map { MessagesFormatting.cocoaNanoseconds($0, rounding: .up) }
        return try withReadOnlyDatabase { connection in
            let columns = try connection.columns(in: "message")
            var branches: [String] = []
            var bindings: [SmithSQLiteValue] = []
            if columns.contains("date_edited") {
                let predicates = Self.changePredicates(
                    column: "m.date_edited", cutoff: cutoff, upperCutoff: upperCutoff,
                    conversationID: conversationID, into: &bindings
                )
                branches.append("""
                    SELECT j.chat_id, m.guid, m.date_edited AS changed
                    FROM message AS m
                    CROSS JOIN chat_message_join AS j ON j.message_id = m.ROWID
                    WHERE \(predicates)
                    """)
            }
            if columns.contains("date_retracted") {
                let retractions = conversationID == nil
                    ? "message AS m CROSS JOIN chat_message_join AS j ON j.message_id = m.ROWID"
                    : "chat_message_join AS j CROSS JOIN message AS m ON m.ROWID = j.message_id"
                let predicates = Self.changePredicates(
                    column: "m.date_retracted", cutoff: cutoff, upperCutoff: upperCutoff,
                    conversationID: conversationID, into: &bindings
                )
                branches.append("""
                    SELECT j.chat_id, m.guid, m.date_retracted AS changed
                    FROM \(retractions)
                    WHERE \(predicates)
                    """)
            }
            guard !branches.isEmpty else { return [:] }
            let sql = """
                SELECT chat.guid, changes.guid, MAX(changes.changed) FROM (
                    \(branches.joined(separator: "\nUNION ALL\n"))
                ) AS changes
                CROSS JOIN chat ON chat.ROWID = changes.chat_id
                GROUP BY chat.guid, changes.guid
                """
            var changes: [String: [String: Date]] = [:]
            try connection.forEachRow(sql, bindings: bindings) { row in
                if let chat = row.string(at: 0), let guid = row.string(at: 1), let date = row.int64(at: 2) {
                    changes[chat, default: [:]][guid] = MessagesFormatting.cocoaDate(date)
                }
            }
            return changes
        }
    }

    private static func changePredicates(
        column: String,
        cutoff: Int64,
        upperCutoff: Int64?,
        conversationID: String?,
        into bindings: inout [SmithSQLiteValue]
    ) -> String {
        var clauses = ["\(column) >= ?"]
        bindings.append(.integer(cutoff))
        if let upperCutoff {
            clauses.append("\(column) <= ?")
            bindings.append(.integer(upperCutoff))
        }
        if let conversationID {
            clauses.append("j.chat_id = (SELECT ROWID FROM chat WHERE guid = ?)")
            bindings.append(.text(conversationID))
        }
        return clauses.joined(separator: " AND ")
    }

    /// Instant O(1) index probe on `message_idx_date` to see if legacy Cocoa-second rows exist.
    private static func hasLegacySecondDates(_ connection: SmithSQLiteConnection) throws -> Bool {
        let threshold = MessagesFormatting.cocoaSecondsThreshold
        let sql = "SELECT 1 FROM message WHERE date BETWEEN ? AND ? AND date != 0 LIMIT 1"
        let rows = try connection.query(sql, bindings: [.integer(-threshold), .integer(threshold)]) { _ in true }
        return rows.first ?? false
    }

    private static func guids(
        _ connection: SmithSQLiteConnection,
        sql: String,
        bindings: [SmithSQLiteValue] = [],
        handles: Set<String>? = nil
    ) throws -> [String] {
        try withHandleMatcher(connection, handles: handles) {
            var guids: [String] = []
            try connection.forEachRow(sql, bindings: bindings) { row in
                if let guid = row.string(at: 0) {
                    guids.append(guid)
                }
            }
            return guids
        }
    }

    private static func withHandleMatcher<Result>(
        _ connection: SmithSQLiteConnection,
        handles: Set<String>?,
        _ body: () throws -> Result
    ) throws -> Result {
        guard let handles else { return try body() }
        let keys = Set(handles.flatMap(MessagesHandle.keys))
        return try connection.withDeterministicStringPredicate(
            named: "cobble_matches_handle",
            match: { raw in MessagesHandle.keys(raw).contains(where: keys.contains) },
            body
        )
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
    let bindings: [SmithSQLiteValue]

    init(_ filter: IndexedSearchFilter, selecting: Selection, useLegacyNormalization: Bool) {
        var conditions = ["message.guid IS NOT NULL"]
        var bindings: [SmithSQLiteValue] = []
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
        _ filter: IndexedSearchFilter, into conditions: inout [String], bindings: inout [SmithSQLiteValue]
    ) {
        if let guid = filter.conversationGuid {
            conditions.append("chat.guid = ?")
            bindings.append(.text(guid))
        }
        if filter.senderHandles != nil {
            conditions.append("message.handle_id IN (SELECT ROWID FROM handle WHERE cobble_matches_handle(id))")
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
        _ filter: IndexedSearchFilter, legacy: Bool, into conditions: inout [String],
        bindings: inout [SmithSQLiteValue]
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

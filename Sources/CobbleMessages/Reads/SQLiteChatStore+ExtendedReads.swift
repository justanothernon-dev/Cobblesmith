import Foundation
import SmithIdentity
import SmithSQLite

extension SQLiteChatStore {
    func conversationGuids(
        matchingHandles handles: Set<String>, normalize: @escaping @Sendable (String) -> String = { $0 }
    ) throws -> [String] {
        let keys = Set(handles.flatMap { HandleKeys.keys(normalize($0)) })
        guard !keys.isEmpty else { return [] }
        return try withReadOnlyDatabase { connection in
            let sql = """
                SELECT DISTINCT chat.guid
                FROM handle
                JOIN chat_handle_join ON chat_handle_join.handle_id = handle.ROWID
                JOIN chat ON chat.ROWID = chat_handle_join.chat_id
                WHERE
                """
            let ordered = keys.sorted()
            let placeholders = Self.placeholders(count: ordered.count)
            let bindings = ordered.map(SmithSQLiteValue.text)
            let exact = try Self.guids(connection, sql: sql + " handle.id IN (\(placeholders))", bindings: bindings)
            // Search alternate storage spellings too, so they cannot hide an ambiguous target.
            let aliases = try connection.withDeterministicStringPredicate(
                named: "cobble_matches_handle",
                match: { !keys.isDisjoint(with: HandleKeys.keys(normalize($0))) },
                {
                    let fallback = sql + " handle.id NOT IN (\(placeholders)) AND cobble_matches_handle(handle.id)"
                    return try Self.guids(connection, sql: fallback, bindings: bindings)
                }
            )
            return Set(exact + aliases).sorted()
        }
    }

    /// Mirrors the pinned Beeper backward history query, before its mapper skips action/scheduled rows.
    func oldestJoinDateBefore(conversationID: String, beforeRawDate: Int64?, limit: Int) throws -> Int64? {
        try withReadOnlyDatabase { connection in
            let bound = beforeRawDate == nil ? "" : "AND j.message_date < ?"
            let sql = """
                SELECT MIN(message_date) FROM (
                    SELECT j.message_date FROM chat_message_join j
                    JOIN message m ON m.ROWID = j.message_id
                    WHERE j.chat_id = (SELECT ROWID FROM chat WHERE guid = ?) \(bound)
                    ORDER BY j.message_date DESC, j.message_id DESC LIMIT ?
                )
                """
            let bindings = [.text(conversationID)] + (beforeRawDate.map { [.integer($0)] } ?? [])
                + [SmithSQLiteValue.integer(Self.clampedInt64(limit))]
            return try connection.query(sql, bindings: bindings) { $0.int64(at: 0) }.first ?? nil
        }
    }

    func undatedConversationIDs(beforeRowID: Int64?, limit: Int) throws -> [(id: String, rowID: Int64)] {
        try withReadOnlyDatabase { connection in
            let hideDeleted = try connection.tables().contains("chat_recoverable_message_join")
                ? "AND NOT EXISTS (SELECT 1 FROM chat_recoverable_message_join WHERE chat_id = c.ROWID)" : ""
            let bound = beforeRowID == nil ? "" : "AND c.ROWID < ?"
            let sql = """
                SELECT c.guid, c.ROWID FROM chat c
                WHERE (SELECT MAX(j.message_date) FROM chat_message_join j WHERE j.chat_id = c.ROWID) IS NULL
                \(hideDeleted) \(bound)
                ORDER BY c.ROWID DESC LIMIT ?
                """
            let bindings = (beforeRowID.map { [SmithSQLiteValue.integer($0)] } ?? [])
                + [.integer(Self.clampedInt64(limit))]
            return try connection.query(sql, bindings: bindings) { row in
                (row.string(at: 0) ?? "", row.int64(at: 1) ?? 0)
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

    func messageDates(guids: [String], conversationID: String) throws -> [String: Date] {
        try withReadOnlyDatabase { connection in
            var dates: [String: Date] = [:]
            for offset in stride(from: 0, to: guids.count, by: 400) {
                let batch = guids[offset..<min(offset + 400, guids.count)]
                let placeholders = Self.placeholders(count: batch.count)
                let sql = """
                    SELECT m.guid, j.message_date FROM message m
                    JOIN chat_message_join j ON j.message_id = m.ROWID
                    WHERE j.chat_id = (SELECT ROWID FROM chat WHERE guid = ?) AND m.guid IN (\(placeholders))
                    """
                let bindings = [SmithSQLiteValue.text(conversationID)] + batch.map(SmithSQLiteValue.text)
                try connection.forEachRow(sql, bindings: bindings) { row in
                    if let guid = row.string(at: 0), let date = row.int64(at: 1) {
                        dates[guid] = MessagesFormatting.cocoaDate(date)
                    }
                }
            }
            return dates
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

    private static func guids(
        _ connection: SmithSQLiteConnection, sql: String, bindings: [SmithSQLiteValue]
    ) throws -> [String] {
        try connection.query(sql, bindings: bindings) { $0.string(at: 0) }.compactMap { $0 }
    }
}

import Foundation
import IMessage
import SmithSQLite

struct ChatUnreadMetadata: Sendable, Equatable {
    let rowId: Int64
    let isUnread: Bool
    let isMarkedUnread: Bool
    /// `is_from_me` of the newest visible, non-reaction, non-retracted row; `nil` when the chat has none.
    let lastSpeakerIsSelf: Bool?
}

struct MessageMutationState: Sendable, Equatable {
    let present: Bool
    let dateEdited: Int64
    let dateRetracted: Int64
}

extension SQLiteChatStore {
    /// Batch-loads real `chat.ROWID` and unread and manual-unread flags.
    func chatMetadata(guids: [String]) throws -> [String: ChatUnreadMetadata] {
        guard !guids.isEmpty else { return [:] }
        return try withReadOnlyDatabase { connection in
            let chatCols = try connection.columns(in: "chat")
            let msgCols = try connection.columns(in: "message")
            let joinCols = try connection.columns(in: "chat_message_join")
            let lastReadExpr = chatCols.contains("last_read_message_timestamp")
                ? "COALESCE(c.last_read_message_timestamp, 0)" : "0"
            let dateReadExpr = msgCols.contains("date_read") ? "COALESCE(m.date_read, 0)" : "0"
            let orderDateExpr = joinCols.contains("message_date") ? "cm.message_date" : "m.date"
            let columns = MetadataColumns(lastRead: lastReadExpr, dateRead: dateReadExpr, orderDate: orderDateExpr)
            let speaker = Self.lastSpeakerSQL(messageColumns: msgCols, joinColumns: joinCols)
            var result: [String: ChatUnreadMetadata] = [:]
            try connection.withDeterministicStringPredicate(
                named: "cobble_fully_retracted", match: Self.isFullyRetracted,
                {
                    for chunk in Self.chunked(guids, size: 400) {
                        let sql = Self.chatMetadataSQL(count: chunk.count, columns: columns, speaker: speaker)
                        try Self.readChatMetadataChunk(connection, sql: sql, guids: chunk, into: &result)
                    }
                }
            )
            return result
        }
    }

    private struct MetadataColumns {
        let lastRead: String
        let dateRead: String
        let orderDate: String
    }

    private static func chatMetadataSQL(count: Int, columns: MetadataColumns, speaker: String) -> String {
        let placeholders = Self.placeholders(count: count)
        // Correlated LIMIT 1 subqueries hit `chat_message_join_idx_message_date_id_chat_id` directly
        // instead of scanning all 700k+ rows via a window function; `newestRowSQL` keeps that per date encoding.
        let latestIncoming = NormalizedDateBounds.newestRowSQL(
            select: "m.ROWID", from: "chat_message_join cm JOIN message m ON m.ROWID = cm.message_id",
            predicate: "cm.chat_id = c2.ROWID AND m.is_from_me = 0 AND m.item_type = 0 AND m.is_finished = 1 "
                + "AND m.is_system_message = 0",
            date: columns.orderDate, tie: "cm.message_id"
        )
        return """
            SELECT c.guid, c.ROWID, \(columns.lastRead),
                   latest.is_read, latest.date, latest.date_read,
                   \(speaker) AS last_from_me
            FROM chat c
            LEFT JOIN (
                SELECT c2.ROWID AS chat_id, \(latestIncoming) AS latest_mid
                FROM chat c2 WHERE c2.guid IN (\(placeholders))
            ) pick ON pick.chat_id = c.ROWID
            LEFT JOIN (
                SELECT m.ROWID AS mid, m.is_read, m.date, \(columns.dateRead) AS date_read
                FROM message m
            ) latest ON latest.mid = pick.latest_mid
            WHERE c.guid IN (\(placeholders))
            """
    }

    /// Recovers Conversations whose latest `message_date` equals a `getThreads` page boundary cursor.
    func conversationGuids(atLatestRawDate rawDate: Int64, through lower: Int64) throws -> [String] {
        try withReadOnlyDatabase { connection in
            let sql = """
                SELECT DISTINCT c.guid FROM chat_message_join j
                CROSS JOIN chat c ON c.ROWID = j.chat_id
                WHERE j.message_date BETWEEN ? AND ?
                  AND NOT EXISTS (
                      SELECT 1 FROM chat_message_join newer
                      WHERE newer.chat_id = j.chat_id AND newer.message_date > ?
                  )
                """
            let bindings: [SmithSQLiteValue] = [.integer(lower), .integer(rawDate), .integer(rawDate)]
            return try connection.query(sql, bindings: bindings) { $0.string(at: 0) }.compactMap { $0 }
        }
    }

    /// Every Conversation with a non-empty `chat.display_name` (the source of a group's title). Matching
    /// happens in Swift so live and fixture engines compare titles the same way.
    func titledConversations() throws -> [(guid: String, title: String)] {
        try withReadOnlyDatabase { connection in
            let columns = try connection.columns(in: "chat")
            guard columns.contains("display_name"), columns.contains("style") else { return [] }
            let sql = """
                SELECT guid, display_name FROM chat WHERE display_name IS NOT NULL AND display_name <> '' AND style = 43
                """
            return try connection.query(sql) { row -> (guid: String, title: String)? in
                guard let guid = row.string(at: 0), let title = row.string(at: 1) else { return nil }
                return (guid, title)
            }.compactMap { $0 }
        }
    }

    private static func readChatMetadataChunk(
        _ connection: SmithSQLiteConnection,
        sql: String,
        guids: [String],
        into result: inout [String: ChatUnreadMetadata]
    ) throws {
        let bindings = (guids + guids).map(SmithSQLiteValue.text)
        try connection.forEachRow(sql, bindings: bindings) { row in
            guard let guid = row.string(at: 0), let rowId = row.int64(at: 1) else { return }
            let lastReadTimestamp = row.int64(at: 2) ?? 0
            let hasLatest = row.value(at: 3) != .null
            let isUnread = hasLatest && !row.bool(at: 3)
            let latestDate = row.int64(at: 4) ?? 0
            let dateRead = row.int64(at: 5) ?? 0
            let lastSpeakerIsSelf: Bool? = row.value(at: 6) == .null ? nil : row.bool(at: 6)
            let isMarkedUnread = isUnread && (
                dateRead > 0 || (lastReadTimestamp > 0 && lastReadTimestamp >= latestDate)
            )
            result[guid] = ChatUnreadMetadata(
                rowId: rowId, isUnread: isUnread, isMarkedUnread: isMarkedUnread,
                lastSpeakerIsSelf: lastSpeakerIsSelf
            )
        }
    }

    /// Whether the user sent the newest visible speaking row, with both date encodings on one clock.
    private static func lastSpeakerSQL(messageColumns: Set<String>, joinColumns: Set<String>) -> String {
        var checks = ["ms.item_type = 0", "ms.is_finished = 1", "ms.is_system_message = 0"]
        if messageColumns.contains("associated_message_type") {
            checks.append("COALESCE(ms.associated_message_type, 0) NOT IN (2000,2001,2002,2003,2004,2005,2006,2007,"
                          + "3000,3001,3002,3003,3004,3005,3006,3007)")
        }
        for column in ["date_retracted", "schedule_type", "was_detonated"] where messageColumns.contains(column) {
            checks.append("COALESCE(ms.\(column), 0) = 0")
        }
        if messageColumns.contains("message_summary_info") {
            checks.append("NOT cobble_fully_retracted(hex(ms.message_summary_info))")
        }
        let date = joinColumns.contains("message_date") ? "cms.message_date" : "ms.date"
        return NormalizedDateBounds.newestRowSQL(
            select: "ms.is_from_me", from: "chat_message_join cms JOIN message ms ON ms.ROWID = cms.message_id",
            predicate: (["cms.chat_id = c.ROWID"] + checks).joined(separator: " AND "), date: date,
            tie: "cms.message_id"
        )
    }

    /// Apple encodes the original part indices in `otr` and the retracted indices in `rp`.
    static func isFullyRetracted(_ hex: String) -> Bool {
        guard !hex.isEmpty, let bytes = MessagesFormatting.hexBytes(hex) else { return false }
        return isFullyRetracted(summaryInfoData: Data(bytes))
    }

    /// True when every original message part recorded in `otr` appears in retracted parts `rp`.
    static func isFullyRetracted(summaryInfoData: Data) -> Bool {
        guard !summaryInfoData.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(from: summaryInfoData, format: nil),
              let summary = plist as? [String: Any],
              let removed = summary["rp"] as? [Int], !removed.isEmpty,
              let original = summary["otr"] as? [String: Any], !original.isEmpty else { return false }
        let indices = original.keys.compactMap(Int.init)
        return indices.count == original.count && Set(indices).isSubset(of: Set(removed))
    }

    /// Batch-loads real `message.ROWID` values keyed by bare Message GUID.
    func messageRowIds(guids: [String]) throws -> [String: Int64] {
        let bare = Array(Set(guids.map { messageGUID(fromID: $0) }))
        guard !bare.isEmpty else { return [:] }
        return try withReadOnlyDatabase { connection in
            var map: [String: Int64] = [:]
            for chunk in Self.chunked(bare, size: 400) {
                let placeholders = Self.placeholders(count: chunk.count)
                let sql = "SELECT guid, ROWID FROM message WHERE guid IN (\(placeholders))"
                try connection.forEachRow(sql, bindings: chunk.map(SmithSQLiteValue.text)) { row in
                    if let guid = row.string("guid"), let rowId = row.int64(at: 1) {
                        map[guid] = rowId
                    }
                }
            }
            return map
        }
    }

    /// Reads `date_edited` and `date_retracted` to prove `edit` and `unsend` actually landed in `chat.db`.
    func messageMutationState(conversationId: String, messageGuid: String) throws -> MessageMutationState {
        let bare = messageGUID(fromID: messageGuid)
        return try withReadOnlyDatabase { connection in
            let columns = try connection.columns(in: "message")
            let editedColumn = columns.contains("date_edited") ? "COALESCE(m.date_edited, 0)" : "0"
            let retractedColumn = columns.contains("date_retracted") ? "COALESCE(m.date_retracted, 0)" : "0"
            let sql = """
                SELECT \(editedColumn), \(retractedColumn)
                FROM chat c
                JOIN chat_message_join j ON j.chat_id = c.ROWID
                JOIN message m ON m.ROWID = j.message_id
                WHERE c.guid = ? AND m.guid = ? LIMIT 1
                """
            let states = try connection.query(sql, bindings: [.text(conversationId), .text(bare)]) { row in
                MessageMutationState(
                    present: true,
                    dateEdited: row.int64(at: 0) ?? 0,
                    dateRetracted: row.int64(at: 1) ?? 0
                )
            }
            return states.first ?? MessageMutationState(present: false, dateEdited: 0, dateRetracted: 0)
        }
    }

    private static func chunked<Element>(_ values: [Element], size: Int) -> [[Element]] {
        stride(from: 0, to: values.count, by: size).map {
            Array(values[$0..<min($0 + size, values.count)])
        }
    }
}

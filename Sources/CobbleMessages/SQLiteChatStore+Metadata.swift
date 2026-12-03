import Foundation
import IMessage
import SmithSQLite

struct ChatUnreadMetadata: Sendable, Equatable {
    let rowId: Int64
    let isUnread: Bool
    let isMarkedUnread: Bool
    let isReactionOnly: Bool
}

struct MessageMutationState: Sendable, Equatable {
    let present: Bool
    let dateEdited: Int64
    let dateRetracted: Int64
}

extension SQLiteChatStore {
    /// Batch-loads real `chat.ROWID` and accurate unread / manual-unread / reaction-only flags.
    func chatMetadata(guids: [String]) throws -> [String: ChatUnreadMetadata] {
        guard !guids.isEmpty else { return [:] }
        return try withReadOnlyDatabase { connection in
            let chatCols = try connection.columns(in: "chat")
            let msgCols = try connection.columns(in: "message")
            let joinCols = try connection.columns(in: "chat_message_join")
            let lastReadExpr = chatCols.contains("last_read_message_timestamp")
                ? "COALESCE(c.last_read_message_timestamp, 0)" : "0"
            let dateReadExpr = msgCols.contains("date_read") ? "COALESCE(m.date_read, 0)" : "0"
            let assocExpr = msgCols.contains("associated_message_type")
                ? "COALESCE(m.associated_message_type, 0)" : "0"
            let orderDateExpr = joinCols.contains("message_date") ? "cm.message_date" : "m.date"
            let subAssocExpr = msgCols.contains("associated_message_type")
                ? "COALESCE(m2.associated_message_type, 0)" : "0"
            let columns = MetadataColumns(
                lastRead: lastReadExpr, dateRead: dateReadExpr, assoc: assocExpr,
                orderDate: orderDateExpr, subAssoc: subAssocExpr
            )
            var result: [String: ChatUnreadMetadata] = [:]
            for chunk in Self.chunked(guids, size: 400) {
                let sql = Self.chatMetadataSQL(count: chunk.count, columns: columns)
                try Self.readChatMetadataChunk(connection, sql: sql, guids: chunk, into: &result)
            }
            return result
        }
    }

    private struct MetadataColumns {
        let lastRead: String
        let dateRead: String
        let assoc: String
        let orderDate: String
        let subAssoc: String
    }

    private static func chatMetadataSQL(count: Int, columns: MetadataColumns) -> String {
        let placeholders = Array(repeating: "?", count: count).joined(separator: ", ")
        // Correlated LIMIT 1 subqueries hit `chat_message_join_idx_message_date_id_chat_id` directly
        // instead of scanning all 700k+ rows via a window function.
        return """
            SELECT c.guid, c.ROWID, \(columns.lastRead),
                   latest.is_read, latest.date, latest.date_read, latest.assoc_type,
                   CASE WHEN latest.is_read = 0 AND latest.assoc_type BETWEEN 2000 AND 3007 THEN
                       EXISTS(
                           SELECT 1 FROM chat_message_join cm2
                           JOIN message m2 ON m2.ROWID = cm2.message_id
                           WHERE cm2.chat_id = c.ROWID
                             AND m2.is_read = 0 AND m2.is_from_me = 0
                             AND m2.item_type = 0 AND m2.is_finished = 1 AND m2.is_system_message = 0
                             AND NOT (\(columns.subAssoc) BETWEEN 2000 AND 3007)
                       )
                   ELSE 0 END AS has_unread_non_reaction
            FROM chat c
            LEFT JOIN (
                SELECT c2.ROWID AS chat_id,
                       (SELECT m.ROWID FROM chat_message_join cm
                        JOIN message m ON m.ROWID = cm.message_id
                        WHERE cm.chat_id = c2.ROWID
                          AND m.is_from_me = 0 AND m.item_type = 0 AND m.is_finished = 1 AND m.is_system_message = 0
                        ORDER BY \(columns.orderDate) DESC, cm.message_id DESC LIMIT 1) AS latest_mid
                FROM chat c2 WHERE c2.guid IN (\(placeholders))
            ) pick ON pick.chat_id = c.ROWID
            LEFT JOIN (
                SELECT m.ROWID AS mid, m.is_read, m.date, \(columns.dateRead) AS date_read,
                       \(columns.assoc) AS assoc_type
                FROM message m
            ) latest ON latest.mid = pick.latest_mid
            WHERE c.guid IN (\(placeholders))
            """
    }

    /// Recovers Conversations whose latest `message_date` equals a `getThreads` page boundary cursor.
    func conversationGuids(atLatestRawDate rawDate: Int64) throws -> [String] {
        try withReadOnlyDatabase { connection in
            let sql = """
                SELECT c.guid FROM chat c
                WHERE (SELECT MAX(cm.message_date) FROM chat_message_join cm WHERE cm.chat_id = c.ROWID) = ?
                """
            return try connection.query(sql, bindings: [.integer(rawDate)]) { $0.string(at: 0) }.compactMap { $0 }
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
            let assocType = row.int64(at: 6) ?? 0
            let hasUnreadNonReaction = row.bool(at: 7)
            let isMarkedUnread = isUnread && (
                dateRead > 0 || (lastReadTimestamp > 0 && lastReadTimestamp >= latestDate)
            )
            let isReactionOnly = isUnread && !isMarkedUnread && (2000...3007).contains(assocType)
                && !hasUnreadNonReaction
            result[guid] = ChatUnreadMetadata(
                rowId: rowId, isUnread: isUnread, isMarkedUnread: isMarkedUnread, isReactionOnly: isReactionOnly
            )
        }
    }

    /// Batch-loads real `message.ROWID` values keyed by bare Message GUID.
    func messageRowIds(guids: [String]) throws -> [String: Int64] {
        let bare = Array(Set(guids.map { messageGUID(fromID: $0) }))
        guard !bare.isEmpty else { return [:] }
        return try withReadOnlyDatabase { connection in
            var map: [String: Int64] = [:]
            for chunk in Self.chunked(bare, size: 400) {
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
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

    /// Reads `date_edited` and `date_retracted` to prove `edit` and `undo-send` actually landed in `chat.db`.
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

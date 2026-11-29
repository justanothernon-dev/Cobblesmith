import Foundation
import GrannyCore
import IMessage
import SQLite3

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
        return try withReadOnlyDatabase { database in
            let chatCols = try Self.tableColumnNames(database, table: "chat")
            let msgCols = try Self.tableColumnNames(database, table: "message")
            let joinCols = try Self.tableColumnNames(database, table: "chat_message_join")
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
                try Self.readChatMetadataChunk(database, sql: sql, guids: chunk, into: &result)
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
        try withReadOnlyDatabase { database in
            let sql = """
                SELECT c.guid FROM chat c
                WHERE (SELECT MAX(cm.message_date) FROM chat_message_join cm WHERE cm.chat_id = c.ROWID) = ?
                """
            let statement = try Self.prepare(database, sql: sql)
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, rawDate)
            var guids: [String] = []
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { return guids }
                guard status == SQLITE_ROW else {
                    throw Self.queryError(database, context: "recover tied chats")
                }
                if let ptr = sqlite3_column_text(statement, 0) {
                    guids.append(String(cString: ptr))
                }
            }
        }
    }

    private static func readChatMetadataChunk(
        _ database: OpaquePointer, sql: String, guids: [String], into result: inout [String: ChatUnreadMetadata]
    ) throws {
        let statement = try prepare(database, sql: sql)
        defer { sqlite3_finalize(statement) }
        for (offset, guid) in (guids + guids).enumerated() {
            sqlite3_bind_text(statement, Int32(offset + 1), guid, -1, transientDestructor)
        }
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw queryError(database, context: "read chat metadata") }
            guard let guidPointer = sqlite3_column_text(statement, 0) else { continue }
            let guid = String(cString: guidPointer)
            let rowId = sqlite3_column_int64(statement, 1)
            let lastReadTimestamp = sqlite3_column_int64(statement, 2)
            let hasLatest = sqlite3_column_type(statement, 3) != SQLITE_NULL
            let isUnread = hasLatest && sqlite3_column_int(statement, 3) == 0
            let latestDate = sqlite3_column_int64(statement, 4)
            let dateRead = sqlite3_column_int64(statement, 5)
            let assocType = sqlite3_column_int(statement, 6)
            let hasUnreadNonReaction = sqlite3_column_int(statement, 7) != 0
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
        return try withReadOnlyDatabase { database in
            var map: [String: Int64] = [:]
            for chunk in Self.chunked(bare, size: 400) {
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
                let sql = "SELECT guid, ROWID FROM message WHERE guid IN (\(placeholders))"
                let statement = try Self.prepare(database, sql: sql)
                defer { sqlite3_finalize(statement) }
                for (offset, guid) in chunk.enumerated() {
                    sqlite3_bind_text(statement, Int32(offset + 1), guid, -1, Self.transientDestructor)
                }
                while true {
                    let status = sqlite3_step(statement)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else {
                        throw Self.queryError(database, context: "read message row IDs")
                    }
                    if let guidPointer = sqlite3_column_text(statement, 0) {
                        map[String(cString: guidPointer)] = sqlite3_column_int64(statement, 1)
                    }
                }
            }
            return map
        }
    }

    /// Reads `date_edited` and `date_retracted` to prove `edit` and `undo-send` actually landed in `chat.db`.
    func messageMutationState(conversationId: String, messageGuid: String) throws -> MessageMutationState {
        let bare = messageGUID(fromID: messageGuid)
        return try withReadOnlyDatabase { database in
            let columns = try Self.tableColumnNames(database, table: "message")
            let editedColumn = columns.contains("date_edited") ? "COALESCE(m.date_edited, 0)" : "0"
            let retractedColumn = columns.contains("date_retracted") ? "COALESCE(m.date_retracted, 0)" : "0"
            let sql = """
                SELECT \(editedColumn), \(retractedColumn)
                FROM chat c
                JOIN chat_message_join j ON j.chat_id = c.ROWID
                JOIN message m ON m.ROWID = j.message_id
                WHERE c.guid = ? AND m.guid = ? LIMIT 1
                """
            let statement = try Self.prepare(database, sql: sql)
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, conversationId, -1, Self.transientDestructor)
            sqlite3_bind_text(statement, 2, bare, -1, Self.transientDestructor)
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE {
                return MessageMutationState(present: false, dateEdited: 0, dateRetracted: 0)
            }
            guard status == SQLITE_ROW else {
                throw Self.queryError(database, context: "read message mutation state")
            }
            return MessageMutationState(
                present: true,
                dateEdited: sqlite3_column_int64(statement, 0),
                dateRetracted: sqlite3_column_int64(statement, 1)
            )
        }
    }

    static func tableColumnNames(_ database: OpaquePointer, table: String) throws -> Set<String> {
        let statement = try prepare(database, sql: "PRAGMA table_info(\(table))")
        defer { sqlite3_finalize(statement) }
        var names = Set<String>()
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return names }
            guard status == SQLITE_ROW else { throw queryError(database, context: "inspect \(table) columns") }
            if let name = sqlite3_column_text(statement, 1) {
                names.insert(String(cString: name))
            }
        }
    }

    private static func chunked<Element>(_ values: [Element], size: Int) -> [[Element]] {
        stride(from: 0, to: values.count, by: size).map {
            Array(values[$0..<min($0 + size, values.count)])
        }
    }
}

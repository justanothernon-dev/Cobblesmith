import Foundation
import IMessage
import SmithSQLite

/// Optional gap check so `watch` never checkpoints past an unjoined Message above `--after-rowid`.
protocol MessagesWatchGapStore: Sendable {
    func unjoinedMinimumRowId(after rowId: Int64) throws -> Int64?
}

/// Read-only `ROWID` queries behind `cobble messages watch --after-rowid` replay and restore detection.
extension SQLiteChatStore: MessagesWatchStore, MessagesWatchGapStore {
    public func unjoinedMinimumRowId(after rowId: Int64) throws -> Int64? {
        let sql = """
        SELECT MIN(m.ROWID) FROM message m
        LEFT JOIN chat_message_join j ON j.message_id = m.ROWID
        WHERE m.ROWID > ? AND j.message_id IS NULL
          AND NOT (COALESCE(m.associated_message_type, 0) BETWEEN 2000 AND 3007)
        """
        return try withReadOnlyDatabase { connection in
            try connection.query(sql, bindings: [.integer(rowId)]) { $0.int64(at: 0) }.first ?? nil
        }
    }

    public func currentMaxMessageRowId() throws -> Int64 {
        try withReadOnlyDatabase { connection in
            // Only advance highWaterRowId across rows already joined to a chat so delayed chat_message_join rows
            // cannot be skipped on consumer restart.
            let sql = """
            SELECT COALESCE(MAX(j.message_id), 0) FROM chat_message_join j
            JOIN message m ON m.ROWID = j.message_id
            """
            return try connection.query(sql) { $0.int64(at: 0) ?? 0 }.first ?? 0
        }
    }

    /// Non-reaction Messages with `ROWID > rowId` in ascending order; a nil filter means every Conversation.
    public func rowsAfter(rowId: Int64, conversationGuids: Set<String>?) throws -> [ReplayRowSnapshot] {
        let guids = conversationGuids?.sorted()
        if let guids, guids.isEmpty {
            return []
        }
        // Exclude only tapback/reaction add/remove rows (2000...3007), matching Beeper's live watcher.
        var sql = """
        SELECT message.ROWID, message.guid, chat.guid FROM message
        JOIN chat_message_join ON chat_message_join.message_id = message.ROWID
        JOIN chat ON chat.ROWID = chat_message_join.chat_id
        WHERE message.ROWID > ? AND NOT (COALESCE(message.associated_message_type, 0) BETWEEN 2000 AND 3007)
        """
        if let guids {
            sql += " AND chat.guid IN (" + Array(repeating: "?", count: guids.count).joined(separator: ", ") + ")"
        }
        sql += " ORDER BY message.ROWID ASC"
        let bindings = [.integer(rowId)] + (guids ?? []).map(SmithSQLiteValue.text)
        return try withReadOnlyDatabase { connection in
            var rows: [ReplayRowSnapshot] = []
            try connection.forEachRow(sql, bindings: bindings) { row in
                guard let rowId = row.int64(at: 0),
                      let messageGuid = row.string(at: 1),
                      let chatGuid = row.string(at: 2) else { return }
                rows.append(ReplayRowSnapshot(
                    rowId: rowId, messageGuid: messageGuid, conversationId: chatGuid
                ))
            }
            return rows
        }
    }

    /// The `message.ROWID` for a Message GUID (including multipart IDs such as `GUID_1`).
    func messageRowId(guid: String) throws -> Int64? {
        let bare = messageGUID(fromID: guid)
        return try withReadOnlyDatabase { connection in
            try connection.query(
                "SELECT ROWID FROM message WHERE guid = ? LIMIT 1",
                bindings: [.text(bare)]
            ) { $0.int64(at: 0) }.first ?? nil
        }
    }
}

/// Deterministic in-memory `MessagesWatchStore` for replay and restore-guard tests.
public final class FixtureMessagesWatchStore: MessagesWatchStore, @unchecked Sendable {
    private let lock = NSLock()
    private var maxRowIdValue: Int64
    private var rowsValue: [ReplayRowSnapshot]

    public init(maxRowId: Int64 = 0, rows: [ReplayRowSnapshot] = []) {
        self.maxRowIdValue = maxRowId
        self.rowsValue = rows
    }

    public func currentMaxMessageRowId() throws -> Int64 {
        lock.withLock { maxRowIdValue }
    }

    public func rowsAfter(rowId: Int64, conversationGuids: Set<String>?) throws -> [ReplayRowSnapshot] {
        lock.withLock {
            rowsValue
                .filter { row in
                    row.rowId > rowId && (conversationGuids == nil || conversationGuids!.contains(row.conversationId))
                }
                .sorted { $0.rowId < $1.rowId }
        }
    }
}

import Foundation
import GrannyCore
import IMessage
import SQLite3

/// Optional gap check so `watch` never checkpoints past an unjoined Message above `--after-rowid`.
protocol MessagesWatchGapStore: Sendable {
    func unjoinedMinimumRowId(after rowId: Int64) throws -> Int64?
}

/// Read-only `ROWID` queries behind `granny messages watch --after-rowid` replay and restore detection.
extension SQLiteChatStore: MessagesWatchStore, MessagesWatchGapStore {
    public func unjoinedMinimumRowId(after rowId: Int64) throws -> Int64? {
        let sql = """
        SELECT MIN(m.ROWID) FROM message m
        LEFT JOIN chat_message_join j ON j.message_id = m.ROWID
        WHERE m.ROWID > ? AND j.message_id IS NULL
          AND NOT (COALESCE(m.associated_message_type, 0) BETWEEN 2000 AND 3007)
        """
        return try withReadOnlyDatabase { database in
            let statement = try WatchSQL.prepare(database, sql: sql)
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, rowId)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw WatchSQL.failure(database, context: "check unjoined messages")
            }
            return sqlite3_column_type(statement, 0) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, 0)
        }
    }
    public func currentMaxMessageRowId() throws -> Int64 {
        try withReadOnlyDatabase { database in
            // Only advance highWaterRowId across rows already joined to a chat so delayed chat_message_join rows
            // cannot be skipped on consumer restart.
            let sql = """
            SELECT COALESCE(MAX(j.message_id), 0) FROM chat_message_join j
            JOIN message m ON m.ROWID = j.message_id
            """
            let statement = try WatchSQL.prepare(database, sql: sql)
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw WatchSQL.failure(database, context: "read the newest message ROWID")
            }
            return sqlite3_column_int64(statement, 0)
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
        return try withReadOnlyDatabase { database in
            let statement = try WatchSQL.prepare(database, sql: sql)
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, rowId)
            for (offset, guid) in (guids ?? []).enumerated() {
                sqlite3_bind_text(statement, Int32(offset + 2), guid, -1, WatchSQL.transient)
            }
            var rows: [ReplayRowSnapshot] = []
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE {
                    return rows
                }
                guard status == SQLITE_ROW else {
                    throw WatchSQL.failure(database, context: "read messages after a ROWID")
                }
                guard let messageGuid = sqlite3_column_text(statement, 1),
                      let chatGuid = sqlite3_column_text(statement, 2) else {
                    continue
                }
                rows.append(ReplayRowSnapshot(
                    rowId: sqlite3_column_int64(statement, 0),
                    messageGuid: String(cString: messageGuid),
                    conversationId: String(cString: chatGuid)
                ))
            }
        }
    }

    /// The `message.ROWID` for a Message GUID (including multipart IDs such as `GUID_1`).
    func messageRowId(guid: String) throws -> Int64? {
        let bare = messageGUID(fromID: guid)
        return try withReadOnlyDatabase { database in
            let statement = try WatchSQL.prepare(database, sql: "SELECT ROWID FROM message WHERE guid = ? LIMIT 1")
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, bare, -1, WatchSQL.transient)
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return nil }
            guard status == SQLITE_ROW else {
                throw WatchSQL.failure(database, context: "read message ROWID")
            }
            return sqlite3_column_int64(statement, 0)
        }
    }
}

/// Statement helpers for the watch queries (the base store keeps its own private).
private enum WatchSQL {
    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func prepare(_ database: OpaquePointer, sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw failure(database, context: "prepare query")
        }
        return statement
    }

    static func failure(_ database: OpaquePointer, context: String) -> GrannyError {
        GrannyError(
            code: "messages_database_query_failed",
            message: "Messages database query failed (\(context)): \(String(cString: sqlite3_errmsg(database)))",
            exitCode: .runtimeOrUncertainFailure
        )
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

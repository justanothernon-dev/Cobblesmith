import Foundation
import GrannyCore
import SQLite3

extension SQLiteChatStore {
    /// Beeper can omit the originator on individual parts of a multipart Message.
    func replyOriginator(conversationId: String, messageGuid: String) throws -> String? {
        let sql = """
        SELECT m.thread_originator_guid, m.thread_originator_part FROM message m
        JOIN chat_message_join j ON j.message_id = m.ROWID JOIN chat c ON c.ROWID = j.chat_id
        WHERE c.guid = ? AND m.guid = ? LIMIT 1
        """
        return try withReadOnlyDatabase { database in
            let roots = try Self.rows(database, sql, [conversationId, messageGuid]) { row -> String? in
                guard let root = Self.string(row, 0), !root.isEmpty else { return nil }
                let part = Self.string(row, 1)?.components(separatedBy: ":").first ?? ""
                if part.isEmpty || part == "0" { return root }
                return root + "_" + (part == String(UInt64.max) ? "-1" : part)
            }
            guard let root = roots.first else {
                throw GrannyError(code: "message_not_found", message: "Message missing from Conversation.",
                                 exitCode: .notFound, retrySafe: true)
            }
            return root
        }
    }

    public func isConversationUnread(conversationId: String) throws -> Bool {
        // Match Beeper's latest eligible incoming message, including its chat_message_join date index.
        let sql = """
        SELECT m.is_read = 0 FROM chat c
        JOIN chat_message_join j ON j.chat_id = c.ROWID JOIN message m ON m.ROWID = j.message_id
        WHERE c.guid = ? AND m.is_from_me = 0 AND m.item_type = 0 AND m.is_finished = 1 AND m.is_system_message = 0
        ORDER BY j.message_date DESC, j.message_id DESC LIMIT 1
        """
        return try withReadOnlyDatabase { database in
            try Self.rows(database, sql, [conversationId]) { sqlite3_column_int($0, 0) != 0 }.first ?? false
        }
    }

    public func newestIncomingMessages(
        conversationId: String, afterMessageId: String
    ) throws -> [GrannyErrorMessagePreview] {
        let anchorSQL = """
        SELECT m.ROWID FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID
        JOIN chat c ON c.ROWID = j.chat_id WHERE c.guid = ? AND m.guid = ?
        """
        let messageSQL = """
        SELECT m.guid, m.date, h.id, m.text FROM chat c
        JOIN chat_message_join j ON j.chat_id = c.ROWID JOIN message m ON m.ROWID = j.message_id
        LEFT JOIN handle h ON h.ROWID = m.handle_id
        WHERE c.guid = ? AND m.ROWID > CAST(? AS INTEGER) AND m.is_from_me = 0 ORDER BY m.ROWID
        """
        return try withReadOnlyDatabase { database in
            let bindings = [conversationId, afterMessageId]
            let anchors = try Self.rows(database, anchorSQL, bindings) { sqlite3_column_int64($0, 0) }
            guard let anchor = anchors.first else {
                throw GrannyError(code: "message_not_found", message: "Freshness anchor missing from Conversation.",
                                 exitCode: .notFound, retrySafe: true, hint: "Read the Conversation again.")
            }
            let formatter = ISO8601DateFormatter()
            return try Self.rows(database, messageSQL, [conversationId, String(anchor)]) { row in
                let date = Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 1) / 1_000_000_000)
                return GrannyErrorMessagePreview(id: Self.string(row, 0) ?? "", timestamp: formatter.string(from: date),
                                                sender: Self.string(row, 2) ?? "", text: Self.string(row, 3))
            }
        }
    }

    public func matchingConversations(normalizedHandles: Set<String>) throws -> [ParticipantConversationSnapshot] {
        guard !normalizedHandles.isEmpty else { return [] }
        let sql = """
        SELECT c.guid, h.id FROM chat_handle_join j JOIN chat c ON c.ROWID = j.chat_id
        JOIN handle h ON h.ROWID = j.handle_id
        """
        return try withReadOnlyDatabase { database in
            _ = try Self.rows(database, "BEGIN", []) { _ in () }
            let msgColumns = try Self.tableColumnNames(database, table: "message")
            let nonReaction = msgColumns.contains("associated_message_type")
                ? " AND NOT (COALESCE(m.associated_message_type, 0) BETWEEN 2000 AND 3007)" : ""
            let latestSQL = """
            SELECT m.guid FROM chat c JOIN chat_message_join j ON j.chat_id = c.ROWID
            JOIN message m ON m.ROWID = j.message_id WHERE c.guid = ? AND m.is_from_me = 1\(nonReaction)
            ORDER BY j.message_date DESC, j.message_id DESC LIMIT 1
            """
            let pairs = try Self.rows(database, sql, []) { (Self.string($0, 0) ?? "", Self.string($0, 1) ?? "") }
            let handles = Set(pairs.map { $0.1 })
            let lookup = Dictionary(uniqueKeysWithValues: handles.map { ($0, Self.normalizedHandle($0)) })
            var participants: [String: Set<String>] = [:]
            for (chat, handle) in pairs {
                participants[chat, default: []].insert(lookup[handle] ?? handle)
            }
            return try participants.keys.sorted().compactMap { chat in
                guard participants[chat] == normalizedHandles else { return nil }
                let latest = try Self.rows(database, latestSQL, [chat]) { Self.string($0, 0) }.first ?? nil
                return .init(conversationId: chat, latestMessageId: latest)
            }
        }
    }

    /// Canonical Handles can be compared directly. Only local or formatted numbers need phone metadata.
    static func normalizedHandle(_ raw: String) -> String {
        let handle = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if handle.contains("@") { return handle.lowercased() }
        if handle.hasPrefix("+"), handle.dropFirst().allSatisfy(\.isNumber) { return handle }
        return GrannyCore.canParseSamplePhoneNumber(handle) ?? handle
    }

    private static func string(_ row: OpaquePointer, _ index: Int32) -> String? {
        sqlite3_column_text(row, index).map { String(cString: $0) }
    }

    private static func rows<Value>(
        _ database: OpaquePointer, _ sql: String, _ bindings: [String], _ map: (OpaquePointer) -> Value
    ) throws -> [Value] {
        func failure() -> GrannyError {
            GrannyError(code: "messages_database_query_failed", message: String(cString: sqlite3_errmsg(database)),
                        exitCode: .runtimeOrUncertainFailure)
        }
        var pointer: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &pointer, nil) == SQLITE_OK, let statement = pointer else {
            throw failure()
        }
        defer { sqlite3_finalize(statement) }
        for (index, value) in bindings.enumerated() {
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(statement, Int32(index + 1), value, -1, copy) == SQLITE_OK else { throw failure() }
        }
        var results: [Value] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: results.append(map(statement))
            case SQLITE_DONE: return results
            default: throw failure()
            }
        }
    }
}

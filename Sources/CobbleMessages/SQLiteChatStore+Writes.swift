import Foundation
import SmithCore
import SmithIdentity
import SmithSQLite

extension SQLiteChatStore {
    /// Beeper can omit the originator on individual parts of a multipart Message.
    func replyOriginator(conversationId: String, messageGuid: String) throws -> String? {
        let sql = """
        SELECT m.thread_originator_guid, m.thread_originator_part FROM message m
        JOIN chat_message_join j ON j.message_id = m.ROWID JOIN chat c ON c.ROWID = j.chat_id
        WHERE c.guid = ? AND m.guid = ? LIMIT 1
        """
        return try withReadOnlyDatabase { connection in
            let bindings: [SmithSQLiteValue] = [.text(conversationId), .text(messageGuid)]
            let roots = try connection.query(sql, bindings: bindings) { row -> String? in
                guard let root = row.string(at: 0), !root.isEmpty else { return nil }
                let part = row.string(at: 1)?.components(separatedBy: ":").first ?? ""
                if part.isEmpty || part == "0" { return root }
                return root + "_" + (part == String(UInt64.max) ? "-1" : part)
            }
            guard let root = roots.first else {
                throw SmithError(code: "message_not_found", message: "Message missing from Conversation.",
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
        return try withReadOnlyDatabase { connection in
            try connection.query(sql, bindings: [.text(conversationId)]) { $0.bool(at: 0) }.first ?? false
        }
    }

    public func newestIncomingMessages(
        conversationId: String, afterMessageId: String
    ) throws -> [SmithErrorMessagePreview] {
        let anchorSQL = """
        SELECT m.ROWID FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID
        JOIN chat c ON c.ROWID = j.chat_id WHERE c.guid = ? AND m.guid = ?
        """
        let messageSQL = """
        SELECT m.guid, m.date, h.id, m.text FROM chat c
        JOIN chat_message_join j ON j.chat_id = c.ROWID JOIN message m ON m.ROWID = j.message_id
        LEFT JOIN handle h ON h.ROWID = m.handle_id
        WHERE c.guid = ? AND m.ROWID > ? AND m.is_from_me = 0 ORDER BY m.ROWID
        """
        return try withReadOnlyDatabase { connection in
            let anchors = try connection.query(anchorSQL, bindings: [.text(conversationId), .text(afterMessageId)]) {
                $0.int64(at: 0)
            }
            guard let anchor = anchors.first ?? nil else {
                throw SmithError(code: "message_not_found", message: "Freshness anchor missing from Conversation.",
                                 exitCode: .notFound, retrySafe: true, hint: "Read the Conversation again.")
            }
            let formatter = ISO8601DateFormatter()
            return try connection.query(messageSQL, bindings: [.text(conversationId), .integer(anchor)]) { row in
                let date = Date(timeIntervalSinceReferenceDate: (row.double(at: 1) ?? 0) / 1_000_000_000)
                return SmithErrorMessagePreview(
                    id: row.string(at: 0) ?? "", timestamp: formatter.string(from: date),
                    sender: row.string(at: 2) ?? "", text: row.string(at: 3)
                )
            }
        }
    }

    public func matchingConversations(normalizedHandles: Set<String>) throws -> [ParticipantConversationSnapshot] {
        guard !normalizedHandles.isEmpty else { return [] }
        let sql = """
        SELECT c.guid, h.id FROM chat_handle_join j JOIN chat c ON c.ROWID = j.chat_id
        JOIN handle h ON h.ROWID = j.handle_id
        """
        return try withReadOnlyDatabase { connection in
            let msgColumns = try connection.columns(in: "message")
            let nonReaction = msgColumns.contains("associated_message_type")
                ? " AND NOT (COALESCE(m.associated_message_type, 0) BETWEEN 2000 AND 3007)" : ""
            let latestSQL = """
            SELECT m.guid FROM chat c JOIN chat_message_join j ON j.chat_id = c.ROWID
            JOIN message m ON m.ROWID = j.message_id WHERE c.guid = ? AND m.is_from_me = 1\(nonReaction)
            ORDER BY j.message_date DESC, j.message_id DESC LIMIT 1
            """
            let pairs = try connection.query(sql) { ($0.string(at: 0) ?? "", $0.string(at: 1) ?? "") }
            let handles = Set(pairs.map { $0.1 })
            let lookup = Dictionary(uniqueKeysWithValues: handles.map { ($0, Self.normalizedHandle($0)) })
            var participants: [String: Set<String>] = [:]
            for (chat, handle) in pairs {
                participants[chat, default: []].insert(lookup[handle] ?? handle)
            }
            return try participants.keys.sorted().compactMap { chat in
                guard participants[chat] == normalizedHandles else { return nil }
                let latest = try connection.query(latestSQL, bindings: [.text(chat)]) { $0.string(at: 0) }.first ?? nil
                return .init(conversationId: chat, latestMessageId: latest)
            }
        }
    }

    /// Canonical Handles can be compared directly. Only local or formatted numbers need phone metadata.
    static func normalizedHandle(_ raw: String) -> String {
        let handle = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if handle.contains("@") { return handle.lowercased() }
        if handle.hasPrefix("+"), handle.dropFirst().allSatisfy(\.isNumber) { return handle }
        return SmithIdentity.canParseSamplePhoneNumber(handle) ?? handle
    }
}

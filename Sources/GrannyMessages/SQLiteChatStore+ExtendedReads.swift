import Foundation
import SQLite3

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
        let query = MessageMetadataQuery(filter, selectingConversations: false)
        let guids = try withReadOnlyDatabase { database in
            try Self.guids(database, sql: query.sql, bindings: query.bindings, handles: filter.senderHandles)
        }
        var seen = Set<String>()
        return guids.filter { seen.insert($0).inserted }
    }

    // The same metadata predicate lets live search skip chats with no eligible messages.
    func indexedConversationGuids(matching filter: IndexedSearchFilter) throws -> Set<String> {
        let query = MessageMetadataQuery(filter, selectingConversations: true)
        return try withReadOnlyDatabase { database in
            Set(try Self.guids(database, sql: query.sql, bindings: query.bindings, handles: filter.senderHandles))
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
        // The binding stays alive until the statement finishes and the function is unregistered.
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
    // Older databases store Cocoa seconds. Normalize to integer nanoseconds for filtering and sorting.
    private static let secondsThreshold = MessagesFormatting.cocoaSecondsThreshold
    private static let date = """
        (CASE WHEN message.date BETWEEN -\(secondsThreshold) AND \(secondsThreshold)
              THEN message.date * 1000000000 ELSE message.date END)
        """

    let sql: String
    let bindings: [SQLBinding]

    init(_ filter: IndexedSearchFilter, selectingConversations: Bool) {
        var conditions = ["message.guid IS NOT NULL"]
        var bindings: [SQLBinding] = []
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
        if let since = filter.since {
            conditions.append("\(Self.date) / 1000000000.0 >= ?")
            bindings.append(.real(since.timeIntervalSinceReferenceDate))
        }
        if let before = filter.before {
            conditions.append("\(Self.date) / 1000000000.0 <= ?")
            bindings.append(.real(before.timeIntervalSinceReferenceDate))
        }
        if filter.mediaOnly {
            conditions.append("message.cache_has_attachments = 1")
        }
        self.bindings = bindings
        let columns = selectingConversations ? "DISTINCT chat.guid" : "message.guid"
        let order = selectingConversations ? "" : "ORDER BY \(Self.date) DESC, message.ROWID DESC"
        sql = """
            SELECT \(columns)
            FROM message
            JOIN chat_message_join ON chat_message_join.message_id = message.ROWID
            JOIN chat ON chat.ROWID = chat_message_join.chat_id
            WHERE \(conditions.joined(separator: " AND "))
            \(order)
            """
    }
}

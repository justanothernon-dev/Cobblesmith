import Foundation
import IMDatabase
import SmithCore
import SmithIdentity
import SmithSQLite

/// One chronological Message line streamed for Semantic Index session slicing.
public struct MessagesSemanticLine: Codable, Sendable, Equatable {
    public let speaker: String
    public let text: String
    public let timestamp: Int64

    public init(speaker: String, text: String, timestamp: Int64) {
        self.speaker = speaker
        self.text = text
        self.timestamp = timestamp
    }
}

/// One Conversation's active metadata and chronological Message lines within a scan window.
public struct MessagesSemanticConversation: Codable, Sendable, Equatable {
    public let id: String
    public let title: String?
    public let lines: [MessagesSemanticLine]
    /// `true` when the only other participant is one of the Mac owner's own Handles; omitted otherwise.
    public let isSelfChat: Bool?

    public init(id: String, title: String?, lines: [MessagesSemanticLine], isSelfChat: Bool = false) {
        self.id = id
        self.title = title
        self.lines = lines
        self.isSelfChat = isSelfChat ? true : nil
    }
}

/// Matches Conversation IDs against user-configured exclusions: a full Conversation ID, or the Handle of a
/// one-to-one Conversation (for example `+15550100101` matches `iMessage;-;+15550100101`).
public enum MessagesConversationExclusion {
    public static func matches(_ conversationID: String, patterns: [String]) -> Bool {
        let id = conversationID.lowercased()
        return patterns.contains { raw in
            let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !pattern.isEmpty else { return false }
            return id == pattern || id.hasSuffix(";-;" + pattern)
        }
    }
}

/// One bounded page of Conversations from `SQLiteChatStore.scanConversationsForIndexing`.
public struct MessagesSemanticScanBatch: Sendable, Equatable {
    public let conversations: [MessagesSemanticConversation]
    public let nextCursor: String?

    public init(conversations: [MessagesSemanticConversation], nextCursor: String?) {
        self.conversations = conversations
        self.nextCursor = nextCursor
    }
}

extension SQLiteChatStore {
    /// Streams chronological Conversation text directly from a read-only `chat.db` snapshot in bounded Conversation
    /// pages, decoding `attributedBody` only when `message.text` is absent and skipping tapbacks and unsent rows.
    public func scanConversationsForIndexing(
        afterRowID: Int64 = 0,
        limit: Int = 400,
        since: Date? = nil,
        windowStart: Date? = nil,
        contactResolver: ContactResolver = ContactResolver()
    ) throws -> MessagesSemanticScanBatch {
        let pageSize = max(1, min(limit, 800))
        let rawPage = try withReadOnlyDatabase { connection in
            let schema = try SemanticScanSchema(connection)
            let fetched = try Self.fetchCandidateChats(
                connection, schema: schema, afterRowID: afterRowID, limit: pageSize + 1, since: since
            )
            let hasMore = fetched.count > pageSize
            let selected = hasMore ? Array(fetched.prefix(pageSize)) : fetched
            guard !selected.isEmpty else {
                return RawScanPage(chats: [], participants: [:], lines: [:], nextCursor: nil)
            }
            let chatIDs = selected.map(\.rowID)
            let participants = try Self.fetchParticipants(connection, schema: schema, chatIDs: chatIDs)
            let lines = try Self.fetchLines(
                connection, schema: schema, chatIDs: chatIDs, lowerBound: windowStart ?? since
            )
            let cursor = hasMore ? selected.last.map { String($0.rowID) } : nil
            return RawScanPage(chats: selected, participants: participants, lines: lines, nextCursor: cursor)
        }
        return Self.renderScanBatch(rawPage, contactResolver: contactResolver)
    }
}

// MARK: - Private SQLite scan helpers

private struct CandidateChat {
    let rowID: Int64
    let guid: String
    let displayName: String?
    let chatIdentifier: String?
    /// The owner's own Handles this chat sends from (`last_addressed_handle`, `account_login` without its prefix).
    let ownHandles: Set<String>
}

private struct RawMessageLine {
    let isFromMe: Bool
    let handle: String?
    let text: String
    let timestamp: Int64
}

private struct RawScanPage {
    let chats: [CandidateChat]
    let participants: [Int64: [String]]
    let lines: [Int64: [RawMessageLine]]
    let nextCursor: String?
}

private struct SemanticScanSchema {
    let hasHandles: Bool
    let hasChatHandles: Bool
    let hasDisplayName: Bool
    let hasChatIdentifier: Bool
    let hasHandleID: Bool
    let hasAttributedBody: Bool
    let hasItemType: Bool
    let hasAssociatedType: Bool
    let hasDateEdited: Bool
    let hasDateRetracted: Bool
    let hasLastAddressed: Bool
    let hasAccountLogin: Bool
    let legacySeconds: Bool

    init(_ connection: SmithSQLiteConnection) throws {
        let tables = try connection.tables()
        let chatCols = try connection.columns(in: "chat")
        let msgCols = try connection.columns(in: "message")
        hasHandles = tables.contains("handle")
        hasChatHandles = hasHandles && tables.contains("chat_handle_join")
        hasDisplayName = chatCols.contains("display_name")
        hasChatIdentifier = chatCols.contains("chat_identifier")
        hasHandleID = hasHandles && msgCols.contains("handle_id")
        hasAttributedBody = msgCols.contains("attributedBody")
        hasItemType = msgCols.contains("item_type")
        hasAssociatedType = msgCols.contains("associated_message_type")
        hasDateEdited = msgCols.contains("date_edited")
        hasDateRetracted = msgCols.contains("date_retracted")
        hasLastAddressed = chatCols.contains("last_addressed_handle")
        hasAccountLogin = chatCols.contains("account_login")
        let threshold = MessagesFormatting.cocoaSecondsThreshold
        let probe = try connection.query(
            "SELECT 1 FROM message WHERE date BETWEEN ? AND ? AND date != 0 LIMIT 1",
            bindings: [.integer(-threshold), .integer(threshold)]
        ) { _ in true }
        legacySeconds = probe.first ?? false
    }

    func datePredicate(column: String, since: Date) -> (sql: String, binding: SmithSQLiteValue) {
        if legacySeconds {
            let threshold = MessagesFormatting.cocoaSecondsThreshold
            let expr = "(CASE WHEN \(column) BETWEEN -\(threshold) AND \(threshold) "
                + "THEN \(column) * 1000000000 ELSE \(column) END) / 1000000000.0 >= ?"
            return (expr, .real(since.timeIntervalSinceReferenceDate))
        }
        return ("\(column) >= ?", .integer(MessagesFormatting.cocoaNanoseconds(since, rounding: .down)))
    }
}

extension SQLiteChatStore {
    fileprivate static func fetchCandidateChats(
        _ connection: SmithSQLiteConnection,
        schema: SemanticScanSchema,
        afterRowID: Int64,
        limit: Int,
        since: Date?
    ) throws -> [CandidateChat] {
        let displayCol = schema.hasDisplayName ? "c.display_name" : "NULL"
        let identCol = schema.hasChatIdentifier ? "c.chat_identifier" : "NULL"
        let lastCol = schema.hasLastAddressed ? "c.last_addressed_handle" : "NULL"
        let loginCol = schema.hasAccountLogin ? "c.account_login" : "NULL"
        var bindings: [SmithSQLiteValue] = []
        let activeFilter: String
        if let since {
            var branches: [String] = []
            let created = schema.datePredicate(column: "m.date", since: since)
            branches.append(
                "SELECT j.chat_id FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID "
                    + "WHERE \(created.sql)"
            )
            bindings.append(created.binding)
            let cutoff = max(1, MessagesFormatting.cocoaNanoseconds(since, rounding: .down))
            if schema.hasDateEdited {
                branches.append(
                    "SELECT j.chat_id FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID "
                        + "WHERE m.date_edited >= ?"
                )
                bindings.append(.integer(cutoff))
            }
            if schema.hasDateRetracted {
                branches.append(
                    "SELECT j.chat_id FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID "
                        + "WHERE m.date_retracted >= ?"
                )
                bindings.append(.integer(cutoff))
            }
            activeFilter = "AND c.ROWID IN (\(branches.joined(separator: " UNION ")))"
        } else {
            activeFilter = ""
        }
        bindings += [.integer(afterRowID), .integer(Int64(limit))]
        let sql = """
            SELECT c.ROWID, c.guid, \(displayCol), \(identCol), \(lastCol), \(loginCol)
            FROM chat c
            WHERE c.guid IS NOT NULL AND c.guid != '' AND c.ROWID > ? \(activeFilter)
            ORDER BY c.ROWID ASC LIMIT ?
            """
        // `activeFilter` follows `c.ROWID > ?`, so bind `[afterRowID] + activeBindings + [limit]`.
        let orderedBindings = [.integer(afterRowID)] + bindings.dropLast(2) + [.integer(Int64(limit))]
        return try connection.query(sql, bindings: orderedBindings) { row in
            CandidateChat(
                rowID: row.int64(at: 0) ?? 0,
                guid: row.string(at: 1) ?? "",
                displayName: row.string(at: 2),
                chatIdentifier: row.string(at: 3),
                ownHandles: ownHandleSet(lastAddressed: row.string(at: 4), accountLogin: row.string(at: 5))
            )
        }.filter { !$0.guid.isEmpty }
    }

    fileprivate static func fetchParticipants(
        _ connection: SmithSQLiteConnection, schema: SemanticScanSchema, chatIDs: [Int64]
    ) throws -> [Int64: [String]] {
        guard schema.hasChatHandles, !chatIDs.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: chatIDs.count).joined(separator: ", ")
        let sql = """
            SELECT j.chat_id, h.id
            FROM chat_handle_join j
            JOIN handle h ON h.ROWID = j.handle_id
            WHERE j.chat_id IN (\(placeholders))
            ORDER BY j.chat_id ASC, h.ROWID ASC
            """
        var map: [Int64: [String]] = [:]
        try connection.forEachRow(sql, bindings: chatIDs.map(SmithSQLiteValue.integer)) { row in
            guard let chatID = row.int64(at: 0), let handle = row.string(at: 1), !handle.isEmpty else { return }
            map[chatID, default: []].append(handle)
        }
        return map
    }

    fileprivate static func fetchLines(
        _ connection: SmithSQLiteConnection, schema: SemanticScanSchema, chatIDs: [Int64], lowerBound: Date?
    ) throws -> [Int64: [RawMessageLine]] {
        guard !chatIDs.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: chatIDs.count).joined(separator: ", ")
        let handleSelect = schema.hasHandleID ? "h.id" : "NULL"
        let handleJoin = schema.hasHandleID ? "LEFT JOIN handle h ON h.ROWID = m.handle_id" : ""
        let bodySelect = schema.hasAttributedBody ? "m.attributedBody" : "NULL"
        var clauses = ["j.chat_id IN (\(placeholders))"]
        var bindings = chatIDs.map(SmithSQLiteValue.integer)
        if schema.hasItemType { clauses.append("COALESCE(m.item_type, 0) = 0") }
        if schema.hasAssociatedType { clauses.append("COALESCE(m.associated_message_type, 0) = 0") }
        if schema.hasDateRetracted { clauses.append("COALESCE(m.date_retracted, 0) = 0") }
        if let lowerBound {
            let pred = schema.datePredicate(column: "m.date", since: lowerBound)
            clauses.append(pred.sql)
            bindings.append(pred.binding)
        }
        let sql = """
            SELECT j.chat_id, m.date, m.is_from_me, \(handleSelect), m.text, \(bodySelect)
            FROM chat_message_join j
            JOIN message m ON m.ROWID = j.message_id
            \(handleJoin)
            WHERE \(clauses.joined(separator: " AND "))
            ORDER BY j.chat_id ASC, m.date ASC, m.ROWID ASC
            """
        var grouped: [Int64: [RawMessageLine]] = [:]
        try connection.forEachRow(sql, bindings: bindings) { row in
            guard let chatID = row.int64(at: 0),
                  let text = cleanMessageText(plain: row.string(at: 4), attributed: row.data(at: 5)) else { return }
            let stamp = Int64(MessagesFormatting.cocoaDate(row.int64(at: 1) ?? 0).timeIntervalSince1970.rounded(.down))
            grouped[chatID, default: []].append(RawMessageLine(
                isFromMe: row.bool(at: 2), handle: row.string(at: 3), text: text, timestamp: stamp
            ))
        }
        return grouped
    }

    private static func ownHandleSet(lastAddressed: String?, accountLogin: String?) -> Set<String> {
        // `account_login` reads like `E:name@example.com` or `P:+15550100101`.
        let login = accountLogin.map { raw in
            raw.count > 2 && raw.dropFirst().hasPrefix(":") ? String(raw.dropFirst(2)) : raw
        }
        return Set([lastAddressed, login].compactMap { $0?.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty })
    }

    private static let trimSet: CharacterSet = {
        var set = CharacterSet.whitespacesAndNewlines
        set.insert(charactersIn: "\u{FFFC}\u{FFFD}")
        return set
    }()

    private static func cleanMessageText(plain: String?, attributed: Data?) -> String? {
        if let plain {
            let trimmed = plain.trimmingCharacters(in: trimSet)
            if !trimmed.isEmpty { return trimmed }
        }
        guard let attributed, !attributed.isEmpty,
              let decoded = try? AttributedBodyDecoder.plainText(from: attributed) else { return nil }
        let trimmed = decoded.trimmingCharacters(in: trimSet)
        return trimmed.isEmpty ? nil : trimmed
    }

    fileprivate static func renderScanBatch(
        _ page: RawScanPage, contactResolver: ContactResolver
    ) -> MessagesSemanticScanBatch {
        var uniqueHandles: Set<String> = []
        for list in page.participants.values { uniqueHandles.formUnion(list) }
        for list in page.lines.values {
            for line in list {
                if let handle = line.handle, !handle.isEmpty { uniqueHandles.insert(handle) }
            }
        }
        var names: [String: String] = [:]
        if !uniqueHandles.isEmpty, let resolved = try? contactResolver.resolveHandles(Array(uniqueHandles)) {
            for entry in resolved {
                if let display = entry.contact?.displayName, !display.isEmpty {
                    names[entry.rawHandle] = display
                }
            }
        }
        let conversations = page.chats.map { chat -> MessagesSemanticConversation in
            let title = resolvedTitle(chat: chat, participants: page.participants[chat.rowID] ?? [], names: names)
            let lines = (page.lines[chat.rowID] ?? []).map { raw -> MessagesSemanticLine in
                let speaker = raw.isFromMe ? "Me" : (raw.handle.map { names[$0] ?? $0 } ?? "")
                return MessagesSemanticLine(speaker: speaker, text: raw.text, timestamp: raw.timestamp)
            }
            let members = page.participants[chat.rowID] ?? []
            let isSelf = members.count == 1 && chat.ownHandles.contains(members[0].lowercased())
            return MessagesSemanticConversation(id: chat.guid, title: title, lines: lines, isSelfChat: isSelf)
        }
        return MessagesSemanticScanBatch(conversations: conversations, nextCursor: page.nextCursor)
    }

    private static func resolvedTitle(
        chat: CandidateChat, participants: [String], names: [String: String]
    ) -> String? {
        if let explicit = chat.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if !participants.isEmpty {
            let shown = participants.prefix(4).map { names[$0] ?? $0 }.joined(separator: ", ")
            return participants.count > 4 ? "\(shown), +\(participants.count - 4)" : shown
        }
        if let ident = chat.chatIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !ident.isEmpty {
            return ident
        }
        return nil
    }
}

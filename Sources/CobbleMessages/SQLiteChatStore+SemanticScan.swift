import Foundation
import IMDatabase
import SmithCore
import SmithIdentity
import SmithSQLite

extension SQLiteChatStore {
    /// 8 MiB soft JSON budget per page (~10.7 MiB base64 on the wire), safely below the 32 MiB host frame limit.
    public static let defaultSemanticScanMaxBytes = 8 * 1024 * 1024
    /// 3-minute rewind on `m.date` catches macOS 27.2.1 2-minute undo-sends where `date_retracted` stays 0.
    private static let undoSendRewindSeconds: TimeInterval = 180

    /// Streams chronological Conversation text directly from a read-only `chat.db` snapshot in byte-budgeted pages,
    /// splitting mega-Conversations at chronological message boundaries when a single chat exceeds `maxBytes`.
    public func scanConversationsForIndexing(
        afterRowID: Int64 = 0,
        limit: Int = 400,
        since: Date? = nil,
        windowStart: Date? = nil,
        contactResolver: ContactResolver = ContactResolver(),
        maxBytes: Int = SQLiteChatStore.defaultSemanticScanMaxBytes
    ) throws -> MessagesSemanticScanBatch {
        try scanConversationsForIndexing(
            cursor: MessagesSemanticScanCursor(chatRowID: afterRowID),
            limit: limit,
            since: since,
            windowStart: windowStart,
            contactResolver: contactResolver,
            maxBytes: maxBytes
        )
    }

    public func scanConversationsForIndexing(
        cursor: MessagesSemanticScanCursor,
        limit: Int = 400,
        since: Date? = nil,
        windowStart: Date? = nil,
        contactResolver: ContactResolver = ContactResolver(),
        maxBytes: Int = SQLiteChatStore.defaultSemanticScanMaxBytes
    ) throws -> MessagesSemanticScanBatch {
        let pageSize = max(1, min(limit, 800))
        let byteBudget = max(256, maxBytes)
        let rawPage = try withReadOnlyDatabase { connection in
            let schema = try SemanticScanSchema(connection)
            let fetched = try Self.fetchCandidateChats(
                connection, schema: schema, cursor: cursor, limit: pageSize + 1, since: since
            )
            guard !fetched.isEmpty else {
                return SemanticScanRawPage(
                    chats: [], participants: [:], lines: [:], partialChatID: nil, nextCursor: nil, decodeFailures: 0
                )
            }
            let hasMoreBeyondLimit = fetched.count > pageSize
            let candidates = hasMoreBeyondLimit ? Array(fetched.prefix(pageSize)) : fetched
            let request = BudgetedPageRequest(
                candidates: candidates,
                hasMoreBeyondLimit: hasMoreBeyondLimit,
                resumeCursor: cursor,
                lowerBound: windowStart ?? since,
                maxBytes: byteBudget
            )
            return try Self.collectBudgetedPage(connection, schema: schema, request: request)
        }
        return Self.renderScanBatch(rawPage, contactResolver: contactResolver)
    }
}

private enum ScanBudgetStop: Error { case reached }

extension SQLiteChatStore {
    fileprivate struct BudgetedPageRequest {
        let candidates: [SemanticScanCandidateChat]
        let hasMoreBeyondLimit: Bool
        let resumeCursor: MessagesSemanticScanCursor
        let lowerBound: Date?
        let maxBytes: Int
    }

    private struct ChatLinesRequest {
        let chatID: Int64
        let lowerBound: Date?
        let afterMessage: (date: Int64, rowID: Int64)?
        let remainingBytes: Int
        let allowFirstLineOverflow: Bool
    }

    private struct ChatLinesOutcome {
        let lines: [SemanticScanRawLine]
        let estimatedBytes: Int
        let hitBudget: Bool
        let lastCursor: (date: Int64, rowID: Int64)?
        let decodeFailures: Int
    }

    fileprivate static func fetchCandidateChats(
        _ connection: SmithSQLiteConnection,
        schema: SemanticScanSchema,
        cursor: MessagesSemanticScanCursor,
        limit: Int,
        since: Date?
    ) throws -> [SemanticScanCandidateChat] {
        let displayCol = schema.hasDisplayName ? "c.display_name" : "NULL"
        let identCol = schema.hasChatIdentifier ? "c.chat_identifier" : "NULL"
        let lastCol = schema.hasLastAddressed ? "c.last_addressed_handle" : "NULL"
        let loginCol = schema.hasAccountLogin ? "c.account_login" : "NULL"
        var activeBindings: [SmithSQLiteValue] = []
        let activeFilter: String
        if let since {
            let activity = buildActivityFilter(schema: schema, since: since)
            activeFilter = activity.sql
            activeBindings = activity.bindings
        } else {
            activeFilter = ""
        }
        let rowComparison = cursor.midConversationPosition != nil ? ">=" : ">"
        let sql = """
            SELECT c.ROWID, c.guid, \(displayCol), \(identCol), \(lastCol), \(loginCol)
            FROM chat c
            WHERE c.guid IS NOT NULL AND c.guid != '' AND c.ROWID \(rowComparison) ? \(activeFilter)
            ORDER BY c.ROWID ASC LIMIT ?
            """
        let orderedBindings = [.integer(cursor.chatRowID)] + activeBindings + [.integer(Int64(limit))]
        return try connection.query(sql, bindings: orderedBindings) { row in
            SemanticScanCandidateChat(
                rowID: row.int64(at: 0) ?? 0,
                guid: row.string(at: 1) ?? "",
                displayName: row.string(at: 2),
                chatIdentifier: row.string(at: 3),
                ownHandles: ownHandleSet(lastAddressed: row.string(at: 4), accountLogin: row.string(at: 5))
            )
        }.filter { !$0.guid.isEmpty }
    }

    private static func buildActivityFilter(
        schema: SemanticScanSchema, since: Date
    ) -> (sql: String, bindings: [SmithSQLiteValue]) {
        var branches: [String] = []
        var bindings: [SmithSQLiteValue] = []
        let created = schema.datePredicate(column: "m.date", since: since.addingTimeInterval(-undoSendRewindSeconds))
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
            // CROSS JOIN scans `message` linearly instead of probing `message` 700k+ times from `chat_message_join`.
            branches.append(
                "SELECT j.chat_id FROM message m CROSS JOIN chat_message_join j ON j.message_id = m.ROWID "
                    + "WHERE m.date_retracted >= ?"
            )
            bindings.append(.integer(cutoff))
        }
        return ("AND c.ROWID IN (\(branches.joined(separator: " UNION ")))", bindings)
    }

    fileprivate static func collectBudgetedPage(
        _ connection: SmithSQLiteConnection,
        schema: SemanticScanSchema,
        request: BudgetedPageRequest
    ) throws -> SemanticScanRawPage {
        var included: [SemanticScanCandidateChat] = []
        var linesByChat: [Int64: [SemanticScanRawLine]] = [:]
        var usedBytes = 0
        var totalLines = 0
        var decodeFailures = 0
        var partialChatID: Int64?
        var nextCursor: String?

        for (index, chat) in request.candidates.enumerated() {
            let chatOverhead = 140 + chat.guid.utf8.count + (chat.displayName?.utf8.count ?? 0)
            if !included.isEmpty && usedBytes + chatOverhead > request.maxBytes {
                nextCursor = MessagesSemanticScanCursor(chatRowID: included[included.count - 1].rowID).encoded
                break
            }
            let messageResume = (index == 0 && chat.rowID == request.resumeCursor.chatRowID)
                ? request.resumeCursor.midConversationPosition : nil
            let linesRequest = ChatLinesRequest(
                chatID: chat.rowID,
                lowerBound: request.lowerBound,
                afterMessage: messageResume,
                remainingBytes: request.maxBytes - usedBytes - chatOverhead,
                allowFirstLineOverflow: totalLines == 0
            )
            let outcome = try fetchLinesForChat(connection, schema: schema, request: linesRequest)
            decodeFailures += outcome.decodeFailures
            if outcome.hitBudget && outcome.lines.isEmpty && !included.isEmpty {
                nextCursor = MessagesSemanticScanCursor(chatRowID: included[included.count - 1].rowID).encoded
                break
            }
            included.append(chat)
            if !outcome.lines.isEmpty { linesByChat[chat.rowID] = outcome.lines }
            usedBytes += chatOverhead + outcome.estimatedBytes
            totalLines += outcome.lines.count
            if outcome.hitBudget, let last = outcome.lastCursor {
                partialChatID = chat.rowID
                nextCursor = MessagesSemanticScanCursor(
                    chatRowID: chat.rowID, afterMessageDate: last.date, afterMessageRowID: last.rowID
                ).encoded
                break
            }
        }
        if nextCursor == nil && request.hasMoreBeyondLimit, let last = included.last {
            nextCursor = MessagesSemanticScanCursor(chatRowID: last.rowID).encoded
        }
        let participants = try fetchParticipants(connection, schema: schema, chatIDs: included.map(\.rowID))
        return SemanticScanRawPage(
            chats: included, participants: participants, lines: linesByChat,
            partialChatID: partialChatID, nextCursor: nextCursor, decodeFailures: decodeFailures
        )
    }

    private static func chatLinesQuery(
        schema: SemanticScanSchema,
        chatID: Int64,
        lowerBound: Date?,
        afterMessage: (date: Int64, rowID: Int64)?
    ) -> (sql: String, bindings: [SmithSQLiteValue]) {
        let handleSelect = schema.hasHandleID ? "h.id" : "NULL"
        let handleJoin = schema.hasHandleID ? "LEFT JOIN handle h ON h.ROWID = m.handle_id" : ""
        let bodySelect = schema.hasAttributedBody ? "m.attributedBody" : "NULL"
        let editedSelect = schema.hasDateEdited ? "COALESCE(m.date_edited, 0)" : "0"
        let summarySelect = schema.hasSummaryInfo ? "m.message_summary_info" : "NULL"
        var clauses = ["j.chat_id = ?"]
        var bindings: [SmithSQLiteValue] = [.integer(chatID)]
        if schema.hasItemType { clauses.append("COALESCE(m.item_type, 0) = 0") }
        if schema.hasAssociatedType { clauses.append("COALESCE(m.associated_message_type, 0) = 0") }
        if schema.hasDateRetracted { clauses.append("COALESCE(m.date_retracted, 0) = 0") }
        if schema.hasScheduleType { clauses.append("COALESCE(m.schedule_type, 0) = 0") }
        if schema.hasWasDetonated { clauses.append("COALESCE(m.was_detonated, 0) = 0") }
        if let lowerBound {
            let pred = schema.datePredicate(column: "m.date", since: lowerBound)
            clauses.append(pred.sql)
            bindings.append(pred.binding)
        }
        if let afterMessage {
            clauses.append("(m.date > ? OR (m.date = ? AND m.ROWID > ?))")
            bindings += [.integer(afterMessage.date), .integer(afterMessage.date), .integer(afterMessage.rowID)]
        }
        let sql = """
            SELECT m.ROWID, m.date, m.is_from_me, \(handleSelect), m.text, \(bodySelect),
                   \(editedSelect), \(summarySelect)
            FROM chat_message_join j
            JOIN message m ON m.ROWID = j.message_id
            \(handleJoin)
            WHERE \(clauses.joined(separator: " AND "))
            ORDER BY m.date ASC, m.ROWID ASC
            """
        return (sql, bindings)
    }

    private static func fetchLinesForChat(
        _ connection: SmithSQLiteConnection,
        schema: SemanticScanSchema,
        request: ChatLinesRequest
    ) throws -> ChatLinesOutcome {
        let query = chatLinesQuery(
            schema: schema, chatID: request.chatID,
            lowerBound: request.lowerBound, afterMessage: request.afterMessage
        )
        var lines: [SemanticScanRawLine] = []
        var estimatedBytes = 0
        var lastCursor: (date: Int64, rowID: Int64)?
        var decodeFailures = 0
        var hitBudget = false
        do {
            try connection.forEachRow(query.sql, bindings: query.bindings) { row in
                if let summary = row.data(at: 7), isFullyRetracted(summaryInfoData: summary) { return }
                let edited = (row.int64(at: 6) ?? 0) != 0
                let (text, failedDecode) = cleanMessageText(
                    plain: row.string(at: 4), attributed: row.data(at: 5), preferAttributed: edited
                )
                if failedDecode { decodeFailures += 1 }
                guard let text else { return }
                let handle = row.string(at: 3)
                let lineBytes = 72 + (handle?.utf8.count ?? 16) + text.utf8.count + (text.utf8.count / 6)
                if estimatedBytes + lineBytes > request.remainingBytes
                    && !(request.allowFirstLineOverflow && lines.isEmpty) {
                    hitBudget = true
                    throw ScanBudgetStop.reached
                }
                let rawDate = row.int64(at: 1) ?? 0
                let msgRowID = row.int64(at: 0) ?? 0
                let stamp = Int64(MessagesFormatting.cocoaDate(rawDate).timeIntervalSince1970.rounded(.down))
                lines.append(
                    SemanticScanRawLine(isFromMe: row.bool(at: 2), handle: handle, text: text, timestamp: stamp)
                )
                estimatedBytes += lineBytes
                lastCursor = (rawDate, msgRowID)
            }
        } catch ScanBudgetStop.reached {
            hitBudget = true
        }
        return ChatLinesOutcome(
            lines: lines, estimatedBytes: estimatedBytes, hitBudget: hitBudget,
            lastCursor: lastCursor, decodeFailures: decodeFailures
        )
    }

    fileprivate static func fetchParticipants(
        _ connection: SmithSQLiteConnection, schema: SemanticScanSchema, chatIDs: [Int64]
    ) throws -> [Int64: [String]] {
        guard schema.hasChatHandles, !chatIDs.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: chatIDs.count).joined(separator: ", ")
        let sql = "SELECT j.chat_id, h.id FROM chat_handle_join j "
            + "JOIN handle h ON h.ROWID = j.handle_id "
            + "WHERE j.chat_id IN (\(placeholders)) ORDER BY j.chat_id ASC, h.ROWID ASC"
        var map: [Int64: [String]] = [:]
        try connection.forEachRow(sql, bindings: chatIDs.map(SmithSQLiteValue.integer)) { row in
            guard let chatID = row.int64(at: 0), let handle = row.string(at: 1), !handle.isEmpty else { return }
            map[chatID, default: []].append(handle)
        }
        return map
    }

    private static func ownHandleSet(lastAddressed: String?, accountLogin: String?) -> Set<String> {
        let login = accountLogin.map { raw in
            raw.count > 2 && raw.dropFirst().hasPrefix(":") ? String(raw.dropFirst(2)) : raw
        }
        return Set([lastAddressed, login].compactMap { $0?.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty })
    }

    private static let trimSet = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\u{FFFC}\u{FFFD}"))

    private static func cleanMessageText(
        plain: String?, attributed: Data?, preferAttributed: Bool
    ) -> (text: String?, decodeFailed: Bool) {
        let cleanedPlain = plain?.trimmingCharacters(in: trimSet)
        if !preferAttributed, let cleanedPlain, !cleanedPlain.isEmpty { return (cleanedPlain, false) }
        var decodeFailed = false
        if let attributed, !attributed.isEmpty {
            do {
                let decoded = try AttributedBodyDecoder.plainText(from: attributed).trimmingCharacters(in: trimSet)
                if !decoded.isEmpty { return (decoded, false) }
            } catch { decodeFailed = true }
        }
        if let cleanedPlain, !cleanedPlain.isEmpty { return (cleanedPlain, decodeFailed) }
        return (nil, decodeFailed)
    }

    fileprivate static func renderScanBatch(
        _ page: SemanticScanRawPage, contactResolver: ContactResolver
    ) -> MessagesSemanticScanBatch {
        var warnings = page.decodeFailures > 0
            ? ["Could not decode attributedBody for \(page.decodeFailures) Messages during scan."] : []
        var uniqueHandles = Set(page.participants.values.joined())
        for line in page.lines.values.joined() where line.handle?.isEmpty == false {
            if let handle = line.handle { uniqueHandles.insert(handle) }
        }
        var names: [String: String] = [:]
        if !uniqueHandles.isEmpty {
            do {
                for entry in try contactResolver.resolveHandles(Array(uniqueHandles)) {
                    if let display = entry.contact?.displayName, !display.isEmpty { names[entry.rawHandle] = display }
                }
            } catch {
                warnings.append("Contact Resolution failed during Messages scan; speaker names fell back to Handles.")
            }
        }
        let conversations = page.chats.map { chat -> MessagesSemanticConversation in
            let members = page.participants[chat.rowID] ?? []
            let title = resolvedTitle(chat: chat, participants: members, names: names)
            let lines = (page.lines[chat.rowID] ?? []).map { raw in
                let speaker = raw.isFromMe ? "Me" : (raw.handle.map { names[$0] ?? $0 } ?? "")
                return MessagesSemanticLine(speaker: speaker, text: raw.text, timestamp: raw.timestamp)
            }
            let isSelf = members.count == 1 && chat.ownHandles.contains(members[0].lowercased())
            return MessagesSemanticConversation(
                id: chat.guid, title: title, lines: lines,
                isSelfChat: isSelf, isPartial: page.partialChatID == chat.rowID
            )
        }
        return MessagesSemanticScanBatch(conversations: conversations, nextCursor: page.nextCursor, warnings: warnings)
    }

    private static func resolvedTitle(
        chat: SemanticScanCandidateChat, participants: [String], names: [String: String]
    ) -> String? {
        if let explicit = chat.displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if !participants.isEmpty {
            let shown = participants.prefix(4).map { names[$0] ?? $0 }.joined(separator: ", ")
            return participants.count > 4 ? "\(shown), +\(participants.count - 4)" : shown
        }
        let ident = chat.chatIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ident?.isEmpty == false ? ident : nil
    }
}

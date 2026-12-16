import Foundation
import IMDatabase
import IMessage
import SmithCore
import SmithSQLite

/// What `chat.db` says about a Conversation's unread state, read the way Beeper reads it.
enum ConversationReadObservation: Sendable, Equatable {
    case unread
    case read
    /// No eligible incoming row (for example an outgoing-only self Conversation): unread state is unprovable.
    case noIncomingRows
}

/// How one reaction key is stored: classic tapbacks by `associated_message_type` (`2000...2005`), custom emoji
/// as type `2006` with the literal `associated_message_emoji`; removals add `1000`.
struct ReactionStorageKey: Sendable, Equatable {
    static let classicKeys = ["heart", "like", "dislike", "laugh", "emphasize", "question"]
    let addType: Int64
    let emoji: String?
    var removeType: Int64 { addType + 1000 }

    init(_ key: String) {
        if let index = Self.classicKeys.firstIndex(of: key) {
            addType = 2000 + Int64(index)
            emoji = nil
        } else {
            addType = 2006
            emoji = key
        }
    }
}

/// The reaction rows on one Message part: every row's highest `ROWID` and the self rows for one key.
struct SelfReactionState: Sendable, Equatable {
    /// Highest `message.ROWID` of any reaction row on the part (`0` when none).
    let maxRowId: Int64
    /// The latest self row for the key: `true` when it adds, `false` when it removes, `nil` when absent.
    let latestIsActive: Bool?
    /// Types of self rows for the key newer than the requested `ROWID`.
    let newerSelfTypes: Set<Int64>
}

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

    /// Reads the latest eligible incoming Message in `chat_message_join` date order, with legacy seconds and
    /// nanosecond dates on one clock.
    func readObservation(conversationId: String) throws -> ConversationReadObservation {
        let newest = NormalizedDateBounds.newestRowSQL(
            select: "m.is_read",
            from: "chat c JOIN chat_message_join j ON j.chat_id = c.ROWID JOIN message m ON m.ROWID = j.message_id",
            predicate: "c.guid = ? AND m.is_from_me = 0 AND m.item_type = 0 AND m.is_finished = 1 "
                + "AND m.is_system_message = 0",
            date: "j.message_date", tie: "j.message_id"
        )
        return try withReadOnlyDatabase { connection in
            // Both date branches bind the Conversation ID.
            let bindings: [SmithSQLiteValue] = [.text(conversationId), .text(conversationId)]
            let rows = try connection.query("SELECT \(newest)", bindings: bindings) { $0.int64(at: 0) }
            guard let isRead = rows.first ?? nil else { return .noIncomingRows }
            return isRead != 0 ? .read : .unread
        }
    }

    /// Every Conversation whose `chat_message_join` row places the Message (by bare GUID), in join order.
    func conversationGuids(containingMessageGuid guid: String) throws -> [String] {
        let sql = """
        SELECT c.guid FROM message m JOIN chat_message_join j ON j.message_id = m.ROWID
        JOIN chat c ON c.ROWID = j.chat_id WHERE m.guid = ? ORDER BY j.ROWID
        """
        return try withReadOnlyDatabase { connection in
            var seen = Set<String>()
            return try connection.query(sql, bindings: [.text(guid)]) { $0.string(at: 0) }
                .compactMap { $0 }.filter { seen.insert($0).inserted }
        }
    }

    /// Reaction rows on one Message part, keyed by the exact `(associated_message_guid, associated_message_type,`
    /// `associated_message_emoji)` triple. `newerThan` selects the self rows written after a pre-dispatch capture.
    /// Only Reaction rows joined to `conversationId` count, so a Message joined to several Conversations cannot
    /// borrow another Conversation's Reaction as proof.
    func selfReactionState(
        conversationId: String, partId: String, key: ReactionStorageKey, newerThan rowId: Int64 = .max
    ) throws -> SelfReactionState {
        let guids = Self.associatedGuids(partId: partId)
        return try withReadOnlyDatabase { connection in
            let columns = try connection.columns(in: "message")
            guard columns.contains("associated_message_guid"), columns.contains("associated_message_type") else {
                throw SmithError(code: "reaction_unverifiable", message: "Messages database has no reaction rows.",
                                 exitCode: .runtimeOrUncertainFailure)
            }
            let hasEmoji = columns.contains("associated_message_emoji")
            if key.emoji != nil && !hasEmoji {
                throw SmithError(code: "reaction_unverifiable", message: "Messages database has no reaction emoji.",
                                 exitCode: .runtimeOrUncertainFailure)
            }
            let sql = """
            SELECT m.ROWID, m.associated_message_type, m.is_from_me, \(hasEmoji ? "m.associated_message_emoji" : "NULL")
            FROM message m WHERE m.associated_message_guid IN (\(Self.placeholders(count: guids.count)))
              AND m.ROWID IN (SELECT j.message_id FROM chat_message_join j JOIN chat c ON c.ROWID = j.chat_id
                              WHERE c.guid = ?)
            ORDER BY m.ROWID DESC
            """
            let bindings = guids.map(SmithSQLiteValue.text) + [.text(conversationId)]
            let rows = try connection.query(sql, bindings: bindings) { row in
                (rowId: row.int64(at: 0) ?? 0, type: row.int64(at: 1) ?? 0, isFromMe: row.bool(at: 2),
                 emoji: row.string(at: 3))
            }
            let mine = rows.filter { row in
                row.isFromMe && [key.addType, key.removeType].contains(row.type)
                    && (key.emoji == nil || row.emoji == key.emoji)
            }
            return SelfReactionState(
                maxRowId: rows.map(\.rowId).max() ?? 0,
                latestIsActive: mine.first.map { $0.type == key.addType },
                newerSelfTypes: Set(mine.filter { $0.rowId > rowId }.map(\.type))
            )
        }
    }

    /// `p:<part>/<guid>`, plus the legacy `bp:<guid>` form Apple writes for a single-part Message.
    static func associatedGuids(partId: String) -> [String] {
        let guid = messageGUID(fromID: partId)
        let suffix = partId.count > guid.count ? String(partId.dropFirst(guid.count + 1)) : ""
        let part = Int(suffix) ?? 0
        return part == 0 ? ["p:0/\(guid)", "bp:\(guid)"] : ["p:\(part)/\(guid)"]
    }

    /// Conversations whose participant Handles, normalized by `normalize`, equal `normalizedHandles` exactly.
    /// Candidates are narrowed to Conversations joined to a matching Handle before their full member sets load.
    func matchingConversations(
        normalizedHandles: Set<String>, normalize: (String) -> String
    ) throws -> [ParticipantConversationSnapshot] {
        guard !normalizedHandles.isEmpty else { return [] }
        return try withReadOnlyDatabase { connection in
            let handleRows = try connection.query("SELECT ROWID, id FROM handle") { row in
                (rowId: row.int64(at: 0) ?? 0, normalized: normalize(row.string(at: 1) ?? ""))
            }
            let wanted = handleRows.filter { normalizedHandles.contains($0.normalized) }.map(\.rowId)
            guard !wanted.isEmpty else { return [] }
            let names = Dictionary(handleRows.map { ($0.rowId, $0.normalized) }) { first, _ in first }
            let hasStyle = try connection.columns(in: "chat").contains("style")
            let candidateSQL = """
            SELECT DISTINCT c.ROWID, c.guid, \(hasStyle ? "c.style" : "NULL") FROM chat_handle_join j
            JOIN chat c ON c.ROWID = j.chat_id
            WHERE j.handle_id IN (\(Self.placeholders(count: wanted.count)))
            """
            let candidates = try connection.query(candidateSQL, bindings: wanted.map(SmithSQLiteValue.integer)) {
                (rowId: $0.int64(at: 0) ?? 0, guid: $0.string(at: 1) ?? "", style: $0.int64(at: 2))
            }
            return try candidates.sorted { $0.guid < $1.guid }.compactMap { chat in
                let members = try connection.query(
                    "SELECT handle_id FROM chat_handle_join WHERE chat_id = ?", bindings: [.integer(chat.rowId)]
                ) { $0.int64(at: 0).flatMap { names[$0] } }
                guard Set(members.compactMap { $0 }) == normalizedHandles else { return nil }
                let latest = try Self.latestOutgoing(connection, chat.rowId)
                let isDirect = chat.style.map { $0 == 45 } ?? chat.guid.contains(";-;")
                return .init(conversationId: chat.guid, latestMessageId: latest, isDirect: isDirect)
            }
        }
    }

    /// Highest `message.ROWID` of any outgoing row in `conversationId` (`0` when absent).
    func latestOutgoingRowId(conversationId: String) throws -> Int64 {
        let sql = """
        SELECT MAX(m.ROWID) FROM chat c JOIN chat_message_join j ON j.chat_id = c.ROWID
        JOIN message m ON m.ROWID = j.message_id WHERE c.guid = ? AND m.is_from_me = 1
        """
        return try withReadOnlyDatabase { connection in
            try connection.query(sql, bindings: [.text(conversationId)]) { $0.int64(at: 0) ?? 0 }.first ?? 0
        }
    }

    /// Outgoing file attachment rows written in `conversationId` after `afterRowId`, for competing-send detection.
    struct OutgoingFileCandidate: Sendable {
        let guid: String
        let fileName: String?
        let totalBytes: Int64?
        let mimeType: String?
    }

    func outgoingFileCandidates(
        conversationId: String, afterRowId: Int64
    ) throws -> [OutgoingFileCandidate] {
        let sql = """
        SELECT m.guid, COALESCE(a.transfer_name, a.filename), a.total_bytes, a.mime_type
        FROM chat c JOIN chat_message_join j ON j.chat_id = c.ROWID
        JOIN message m ON m.ROWID = j.message_id
        JOIN message_attachment_join maj ON maj.message_id = m.ROWID
        JOIN attachment a ON a.ROWID = maj.attachment_id
        WHERE c.guid = ? AND m.is_from_me = 1 AND m.ROWID > ?
        ORDER BY m.ROWID ASC
        """
        return try withReadOnlyDatabase { connection in
            try connection.query(sql, bindings: [.text(conversationId), .integer(afterRowId)]) { row in
                OutgoingFileCandidate(
                    guid: row.string(at: 0) ?? "", fileName: row.string(at: 1),
                    totalBytes: row.int64(at: 2), mimeType: row.string(at: 3)
                )
            }
        }
    }

    private static func latestOutgoing(_ connection: SmithSQLiteConnection, _ chatRowId: Int64) throws -> String? {
        let nonReaction = try connection.columns(in: "message").contains("associated_message_type")
            ? " AND NOT (COALESCE(m.associated_message_type, 0) BETWEEN 2000 AND 3007)" : ""
        let sql = """
        SELECT m.guid FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id
        WHERE j.chat_id = ? AND m.is_from_me = 1\(nonReaction)
        ORDER BY j.message_date DESC, j.message_id DESC LIMIT 1
        """
        return try connection.query(sql, bindings: [.integer(chatRowId)]) { $0.string(at: 0) }.first ?? nil
    }
}

/// One incoming row `--expect-latest` may report, ordered by `(normalizedDate, messageId)`.
private struct IncomingRow {
    let guid: String
    let date: Int64
    let messageId: Int64
    let sender: String?
    let text: String?
}

extension SQLiteChatStore {
    /// `message_date` values below this are legacy seconds; at or above it they are nanoseconds.
    static let legacySecondsCeiling: Int64 = 1_000_000_000_000

    /// Incoming Messages `thread` would show after the freshness anchor, in `(j.message_date, j.message_id)` order.
    /// A uniform store seeks Apple's covering index `chat_message_join_idx_message_date_id_chat_id` directly (no
    /// temporary B-tree sort); a Conversation holding legacy second dates runs one seek per unit and merges them in
    /// Swift under the same rule. Tapbacks, system rows and fully retracted, scheduled or detonated rows never count;
    /// text falls back to `attributedBody` when `m.text IS NULL`, and a multipart anchor (`GUID_1`) is its bare row.
    func newestIncomingMessages(
        conversationId: String, afterMessageId: String
    ) throws -> [SmithErrorMessagePreview] {
        let anchorGuid = messageGUID(fromID: afterMessageId)
        return try withReadOnlyDatabase { connection in
            let anchorSQL = """
            SELECT j.chat_id, j.message_date, j.message_id FROM chat c JOIN chat_message_join j ON j.chat_id = c.ROWID
            JOIN message m ON m.ROWID = j.message_id WHERE c.guid = ? AND m.guid = ? LIMIT 1
            """
            let anchors = try connection.query(anchorSQL, bindings: [.text(conversationId), .text(anchorGuid)]) {
                (chat: $0.int64(at: 0) ?? 0, date: $0.int64(at: 1) ?? 0, messageId: $0.int64(at: 2) ?? 0)
            }
            guard let anchor = anchors.first else {
                throw SmithError(code: "message_not_found", message: "Freshness anchor missing from Conversation.",
                                 exitCode: .notFound, retrySafe: true, hint: "Read the Conversation again.")
            }
            let anchorKey = (Self.normalizedDate(anchor.date), anchor.messageId)
            let select = try Self.incomingSelect(connection)
            let ceiling = Self.legacySecondsCeiling
            var rows: [IncomingRow]
            if try Self.hasLegacySecondDates(connection, chatRowId: anchor.chat) {
                let lowerSeconds = anchorKey.0 / 1_000_000_000
                rows = try Self.seek(connection, select, chat: anchor.chat, range: "j.message_date >= ?",
                                     bindings: [.integer(max(ceiling, anchorKey.0))])
                rows += try Self.seek(connection, select, chat: anchor.chat,
                                      range: "j.message_date >= ? AND j.message_date < ?",
                                      bindings: [.integer(min(lowerSeconds, ceiling)), .integer(ceiling)])
            } else {
                rows = try Self.seek(connection, select, chat: anchor.chat,
                                     range: "(j.message_date, j.message_id) > (?, ?)",
                                     bindings: [.integer(anchor.date), .integer(anchor.messageId)])
            }
            rows = rows.map { IncomingRow(guid: $0.guid, date: Self.normalizedDate($0.date), messageId: $0.messageId,
                                          sender: $0.sender, text: $0.text) }
                .filter { ($0.date, $0.messageId) > anchorKey }
                .sorted { ($0.date, $0.messageId) < ($1.date, $1.messageId) }
            var seen = Set<String>()
            return rows.filter { seen.insert($0.guid).inserted }.map { row in
                SmithErrorMessagePreview(
                    id: row.guid, timestamp: MessagesFormatting.timestampString(MessagesFormatting.cocoaDate(row.date)),
                    sender: row.sender ?? "", text: row.text
                )
            }
        }
    }

    static func normalizedDate(_ raw: Int64) -> Int64 {
        guard raw > -legacySecondsCeiling, raw < legacySecondsCeiling else { return raw }
        let (scaled, overflow) = raw.multipliedReportingOverflow(by: 1_000_000_000)
        return overflow ? (raw < 0 ? .min : .max) : scaled
    }

    /// The row projection and visibility filter shared by both seeks.
    private static func incomingSelect(
        _ connection: SmithSQLiteConnection
    ) throws -> (columns: String, filter: String) {
        let columns = try connection.columns(in: "message")
        var filter = ["m.is_from_me = 0"]
        for column in ["item_type", "is_system_message", "date_retracted", "schedule_type", "was_detonated"]
        where columns.contains(column) {
            filter.append("COALESCE(m.\(column), 0) = 0")
        }
        if columns.contains("associated_message_type") {
            filter.append("NOT (COALESCE(m.associated_message_type, 0) BETWEEN 2000 AND 3007)")
        }
        let body = columns.contains("attributedBody") ? "m.attributedBody" : "NULL"
        let summary = columns.contains("message_summary_info") ? "hex(m.message_summary_info)" : "NULL"
        return ("m.guid, j.message_date, j.message_id, h.id, m.text, \(body), \(summary)",
                filter.joined(separator: " AND "))
    }

    /// `+j.chat_id` keeps the planner on the date index, so `ORDER BY` needs no temporary B-tree.
    static func incomingSeekSQL(columns: String, filter: String, range: String) -> String {
        """
        SELECT \(columns) FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id
        LEFT JOIN handle h ON h.ROWID = m.handle_id
        WHERE \(range) AND +j.chat_id = ? AND \(filter)
        ORDER BY j.message_date, j.message_id
        """
    }

    private static func seek(
        _ connection: SmithSQLiteConnection, _ select: (columns: String, filter: String), chat: Int64,
        range: String, bindings: [SmithSQLiteValue]
    ) throws -> [IncomingRow] {
        let sql = incomingSeekSQL(columns: select.columns, filter: select.filter, range: range)
        return try connection.query(sql, bindings: bindings + [.integer(chat)]) { row -> IncomingRow? in
            if let summary = row.string(at: 6), isFullyRetracted(summary) { return nil }
            return IncomingRow(guid: row.string(at: 0) ?? "", date: row.int64(at: 1) ?? 0,
                               messageId: row.int64(at: 2) ?? 0, sender: row.string(at: 3),
                               text: row.string(at: 4) ?? previewText(row.data(at: 5)))
        }.compactMap { $0 }
    }

    private static func previewText(_ attributed: Data?) -> String? {
        guard let attributed, !attributed.isEmpty,
              let decoded = try? AttributedBodyDecoder.plainText(from: attributed) else { return nil }
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

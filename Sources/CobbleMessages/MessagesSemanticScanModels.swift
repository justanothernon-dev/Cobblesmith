import Foundation
import SmithCore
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
    /// `true` when this Conversation exceeded the batch byte budget and continues on the next page.
    public let isPartial: Bool?

    public init(
        id: String,
        title: String?,
        lines: [MessagesSemanticLine],
        isSelfChat: Bool = false,
        isPartial: Bool = false
    ) {
        self.id = id
        self.title = title
        self.lines = lines
        self.isSelfChat = isSelfChat ? true : nil
        self.isPartial = isPartial ? true : nil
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
    public let warnings: [String]

    public init(
        conversations: [MessagesSemanticConversation],
        nextCursor: String?,
        warnings: [String] = []
    ) {
        self.conversations = conversations
        self.nextCursor = nextCursor
        self.warnings = warnings
    }
}

/// Resume position across `messages index-scan` pages: either a completed chat ROWID (`"42"`)
/// or an intra-Conversation message boundary (`"42:<rawDate>:<messageRowID>"`).
public struct MessagesSemanticScanCursor: Sendable, Equatable {
    public let chatRowID: Int64
    public let afterMessageDate: Int64?
    public let afterMessageRowID: Int64?

    public init(chatRowID: Int64 = 0, afterMessageDate: Int64? = nil, afterMessageRowID: Int64? = nil) {
        self.chatRowID = chatRowID
        self.afterMessageDate = afterMessageDate
        self.afterMessageRowID = afterMessageRowID
    }

    public static func parse(_ raw: String?) throws -> Self {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return Self()
        }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 1, let rowID = Int64(parts[0]), rowID >= 0 {
            return Self(chatRowID: rowID)
        }
        if parts.count == 3,
           let rowID = Int64(parts[0]), rowID >= 0,
           let rawDate = Int64(parts[1]),
           let msgRowID = Int64(parts[2]), msgRowID >= 0 {
            return Self(chatRowID: rowID, afterMessageDate: rawDate, afterMessageRowID: msgRowID)
        }
        throw SmithError(
            code: "invalid_cursor",
            message: "Expected a Messages scan cursor of <chatRowID> or <chatRowID>:<date>:<messageRowID>.",
            exitCode: .usageError
        )
    }

    public var encoded: String {
        if let afterMessageDate, let afterMessageRowID {
            return "\(chatRowID):\(afterMessageDate):\(afterMessageRowID)"
        }
        return String(chatRowID)
    }

    var midConversationPosition: (date: Int64, rowID: Int64)? {
        guard let afterMessageDate, let afterMessageRowID else { return nil }
        return (afterMessageDate, afterMessageRowID)
    }
}

struct SemanticScanCandidateChat {
    let rowID: Int64
    let guid: String
    let displayName: String?
    let chatIdentifier: String?
    let ownHandles: Set<String>
}

struct SemanticScanRawLine {
    let isFromMe: Bool
    let handle: String?
    let text: String
    let timestamp: Int64
}

struct SemanticScanRawPage {
    let chats: [SemanticScanCandidateChat]
    let participants: [Int64: [String]]
    let lines: [Int64: [SemanticScanRawLine]]
    let partialChatID: Int64?
    let nextCursor: String?
    let decodeFailures: Int
}

struct SemanticScanSchema {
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
    let hasSummaryInfo: Bool
    let hasScheduleType: Bool
    let hasWasDetonated: Bool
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
        hasSummaryInfo = msgCols.contains("message_summary_info")
        hasScheduleType = msgCols.contains("schedule_type")
        hasWasDetonated = msgCols.contains("was_detonated")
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

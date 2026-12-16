import Foundation
import SmithCore

/// Structured Write Receipt item emitted in `results[]` for Messages write commands.
public struct WriteReceiptItem: Encodable, Sendable, Equatable {
    public let conversationId: String?
    public let status: String
    public let retrySafe: Bool?
    public let sentMessageId: String?
    public let targetMessageId: String?
    public let threadRootId: String?
    public let created: Bool?
    public let markedRead: Bool?
    public let warning: String?
    public let hint: String?
    public let nextCommand: String?
    public let itemKind: String?
    public let error: ConversationInlineError?
    public let candidates: [SmithCandidate]?
    /// `load-attachment`: `false` when already local, `true` when fetched, absent when uncertain or another verb.
    public let downloaded: Bool?
    /// `load-attachment`: the verified attachments in the canonical read projection.
    public let attachments: [MessageAttachmentItem]?
    /// `update --read`: the requested read state (`status` says whether it was proved).
    public let read: Bool?
    /// `update --muted`: the requested Hide Alerts state (`status` says whether it was proved).
    public let muted: Bool?

    public init(
        conversationId: String? = nil,
        status: String,
        retrySafe: Bool? = nil,
        sentMessageId: String? = nil,
        targetMessageId: String? = nil,
        threadRootId: String? = nil,
        created: Bool? = nil,
        markedRead: Bool? = nil,
        warning: String? = nil,
        hint: String? = nil,
        nextCommand: String? = nil,
        itemKind: String? = nil,
        error: ConversationInlineError? = nil,
        candidates: [SmithCandidate]? = nil,
        downloaded: Bool? = nil,
        attachments: [MessageAttachmentItem]? = nil,
        read: Bool? = nil,
        muted: Bool? = nil
    ) {
        self.conversationId = conversationId
        self.status = status
        self.retrySafe = retrySafe
        self.sentMessageId = sentMessageId
        self.targetMessageId = targetMessageId
        self.threadRootId = threadRootId
        self.created = created
        self.markedRead = markedRead
        self.warning = warning
        self.hint = hint
        self.nextCommand = nextCommand
        self.itemKind = itemKind
        self.error = error
        self.candidates = candidates
        self.downloaded = downloaded
        self.attachments = attachments
        self.read = read
        self.muted = muted
    }
}

/// Options controlling `cobble messages send`: a file, then texts, to one exact Conversation ID.
public struct MessagesSendOptions: Sendable, Equatable {
    public let target: String
    public let texts: [String]
    public let filePath: String?
    /// Quote this Message's Thread Root on every item.
    public let replyTo: String?
    public let markRead: Bool?
    public let expectLatest: String?

    public init(
        target: String, texts: [String] = [], filePath: String? = nil, replyTo: String? = nil,
        markRead: Bool? = nil, expectLatest: String? = nil
    ) {
        self.target = target
        self.texts = texts
        self.filePath = filePath
        self.replyTo = replyTo
        self.markRead = markRead
        self.expectLatest = expectLatest
    }
}

/// Options controlling `cobble messages new`: explicit phone or email Handles and one first text.
public struct MessagesNewOptions: Sendable, Equatable {
    public let recipients: [String]
    public let text: String
    public let markRead: Bool?

    public init(recipients: [String], text: String, markRead: Bool? = nil) {
        self.recipients = recipients
        self.text = text
        self.markRead = markRead
    }
}

/// Options controlling `cobble messages react` (`remove` takes the Reaction off).
public struct MessagesReactionOptions: Sendable, Equatable {
    public let target: String
    public let messageId: String
    public let reaction: String
    public let remove: Bool
    public let markRead: Bool?

    public init(target: String, messageId: String, reaction: String, remove: Bool = false, markRead: Bool? = nil) {
        self.target = target
        self.messageId = messageId
        self.reaction = reaction
        self.remove = remove
        self.markRead = markRead
    }
}

/// Options controlling `cobble messages edit`.
public struct MessagesEditOptions: Sendable, Equatable {
    public let target: String
    public let messageId: String
    public let text: String

    public init(target: String, messageId: String, text: String) {
        self.target = target
        self.messageId = messageId
        self.text = text
    }
}

/// Options controlling `cobble messages unsend`.
public struct MessagesUnsendOptions: Sendable, Equatable {
    public let target: String
    public let messageId: String

    public init(target: String, messageId: String) {
        self.target = target
        self.messageId = messageId
    }
}

/// The one state field an `update` sets.
public enum MessagesUpdateField: Sendable, Equatable {
    case read(Bool)
    case muted(Bool)
}

/// Options controlling `cobble messages update`: one field, applied to each Conversation ID with its own receipt.
public struct MessagesUpdateOptions: Sendable, Equatable {
    public let targets: [String]
    public let field: MessagesUpdateField

    public init(targets: [String], field: MessagesUpdateField) {
        self.targets = targets
        self.field = field
    }
}

/// Options controlling `cobble messages load-attachment`.
public struct MessagesLoadAttachmentOptions: Sendable, Equatable {
    public let target: String
    public let messageId: String

    public init(target: String, messageId: String) {
        self.target = target
        self.messageId = messageId
    }
}

/// The page every Messages write returns: receipts in `results`, exit `5` when any is uncertain or failed.
public typealias MessagesWritePage = SmithPage<EmptyOutcomeExtras, WriteReceiptItem>

extension SmithPage where Extras == EmptyOutcomeExtras, Item == WriteReceiptItem {
    /// A write page: `partialFailure` marks any uncertain, failed or not-sent receipt and exits `5` with `results`.
    static func receipts(_ results: [WriteReceiptItem], partialFailure: Bool = false) -> Self {
        .init(results: results, hasBatchPartialFailure: partialFailure)
    }
}

extension WriteReceiptItem {
    func uncertain(sentMessageId: String? = nil, warning: String?, hint: String?) -> WriteReceiptItem {
        .init(conversationId: conversationId, status: "uncertain", retrySafe: false,
              sentMessageId: sentMessageId ?? self.sentMessageId, targetMessageId: targetMessageId,
              threadRootId: threadRootId, created: created, warning: warning, hint: hint,
              nextCommand: conversationId.map(MessagesFormatting.getCommand(for:)), itemKind: itemKind,
              read: read, muted: muted)
    }

    func verified(sentMessageId: String) -> WriteReceiptItem {
        .init(conversationId: conversationId, status: "verified", sentMessageId: sentMessageId,
              targetMessageId: targetMessageId, threadRootId: threadRootId, created: created, itemKind: itemKind)
    }

    func with(hint: String) -> WriteReceiptItem {
        .init(conversationId: conversationId, status: status, retrySafe: retrySafe, sentMessageId: sentMessageId,
              targetMessageId: targetMessageId, threadRootId: threadRootId, created: created, markedRead: markedRead,
              warning: warning, hint: hint, nextCommand: nextCommand, itemKind: itemKind, read: read, muted: muted)
    }

    /// The cleanup outcome on the final receipt: `markedRead` when proved, or the failure as `warning`.
    func withCleanup(markedRead: Bool, warning: String?) -> WriteReceiptItem {
        .init(conversationId: conversationId, status: status, retrySafe: warning == nil ? retrySafe : false,
              sentMessageId: sentMessageId, targetMessageId: targetMessageId, threadRootId: threadRootId,
              created: created, markedRead: markedRead, warning: warning, hint: hint, nextCommand: nextCommand,
              itemKind: itemKind)
    }

    func loaded(_ attachments: [MessageAttachmentItem], downloaded: Bool) -> WriteReceiptItem {
        .init(conversationId: conversationId, status: "verified", targetMessageId: targetMessageId,
              downloaded: downloaded, attachments: attachments)
    }
}

extension Optional {
    func asyncMap<Mapped>(_ transform: (Wrapped) async throws -> Mapped) async rethrows -> Mapped? {
        guard let value = self else { return nil }
        return try await transform(value)
    }
}

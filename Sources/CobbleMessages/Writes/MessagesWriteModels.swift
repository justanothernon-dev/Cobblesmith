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
        attachments: [MessageAttachmentItem]? = nil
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
    }
}

/// Options controlling `cobble messages send`.
public struct MessagesSendOptions: Sendable, Equatable {
    public let target: String
    public let texts: [String]
    public let filePath: String?
    public let markRead: Bool?
    public let expectLatest: String?

    public init(
        target: String, texts: [String] = [], filePath: String? = nil, markRead: Bool? = nil,
        expectLatest: String? = nil
    ) {
        self.target = target
        self.texts = texts
        self.filePath = filePath
        self.markRead = markRead
        self.expectLatest = expectLatest
    }
}

/// Options controlling `cobble messages new` (`--title` and `--name` are refused by the CLI before this exists).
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

/// Options controlling `cobble messages reply`.
public struct MessagesReplyOptions: Sendable, Equatable {
    public let target: String
    public let messageId: String
    public let text: String?
    public let filePath: String?
    public let markRead: Bool?
    public let expectLatest: String?

    public init(
        target: String, messageId: String, text: String? = nil, filePath: String? = nil, markRead: Bool? = nil,
        expectLatest: String? = nil
    ) {
        self.target = target
        self.messageId = messageId
        self.text = text
        self.filePath = filePath
        self.markRead = markRead
        self.expectLatest = expectLatest
    }
}

/// Options controlling `cobble messages react` and `cobble messages unreact`.
public struct MessagesReactionOptions: Sendable, Equatable {
    public let target: String
    public let messageId: String
    public let reaction: String
    public let markRead: Bool?

    public init(target: String, messageId: String, reaction: String, markRead: Bool? = nil) {
        self.target = target
        self.messageId = messageId
        self.reaction = reaction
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

/// Options controlling `cobble messages undo-send`.
public struct MessagesUndoSendOptions: Sendable, Equatable {
    public let target: String
    public let messageId: String

    public init(target: String, messageId: String) {
        self.target = target
        self.messageId = messageId
    }
}

/// Options controlling multi-target `mark-read`, `mark-unread`, `mute`, and `unmute`.
public struct MessagesBatchTargetOptions: Sendable, Equatable {
    public let targets: [String]

    public init(targets: [String]) {
        self.targets = targets
    }
}

/// Options controlling `cobble messages notify-anyway`.
public struct MessagesNotifyAnywayOptions: Sendable, Equatable {
    public let target: String

    public init(target: String) {
        self.target = target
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
              threadRootId: threadRootId, warning: warning, hint: hint,
              nextCommand: conversationId.map(MessagesFormatting.threadCommand(for:)))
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

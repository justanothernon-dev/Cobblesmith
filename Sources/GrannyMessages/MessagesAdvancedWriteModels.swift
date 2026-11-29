import Foundation
import GrannyCore

/// Options controlling `granny messages reply`.
public struct MessagesReplyOptions: Sendable, Equatable {
    public let target: String
    public let messageId: String
    public let text: String?
    public let filePath: String?
    public let dryRun: Bool?
    public let markRead: Bool?
    public let expectLatest: String?
    public let primaryInstance: Bool

    public init(
        target: String,
        messageId: String,
        text: String? = nil,
        filePath: String? = nil,
        dryRun: Bool? = nil,
        markRead: Bool? = nil,
        expectLatest: String? = nil,
        primaryInstance: Bool = false
    ) {
        self.target = target
        self.messageId = messageId
        self.text = text
        self.filePath = filePath
        self.dryRun = dryRun
        self.markRead = markRead
        self.expectLatest = expectLatest
        self.primaryInstance = primaryInstance
    }
}

/// Options controlling `granny messages react` and `granny messages unreact`.
public struct MessagesReactionOptions: Sendable, Equatable {
    public let target: String
    public let messageId: String
    public let reaction: String
    public let isSticker: Bool
    public let dryRun: Bool?
    public let markRead: Bool?
    public let primaryInstance: Bool

    public init(
        target: String,
        messageId: String,
        reaction: String,
        isSticker: Bool = false,
        dryRun: Bool? = nil,
        markRead: Bool? = nil,
        primaryInstance: Bool = false
    ) {
        self.target = target
        self.messageId = messageId
        self.reaction = reaction
        self.isSticker = isSticker
        self.dryRun = dryRun
        self.markRead = markRead
        self.primaryInstance = primaryInstance
    }
}

/// Options controlling `granny messages edit`.
public struct MessagesEditOptions: Sendable, Equatable {
    public let target: String
    public let messageId: String
    public let text: String
    public let richFormat: Bool
    public let effect: String?
    public let dryRun: Bool?
    public let primaryInstance: Bool

    public init(
        target: String,
        messageId: String,
        text: String,
        richFormat: Bool = false,
        effect: String? = nil,
        dryRun: Bool? = nil,
        primaryInstance: Bool = false
    ) {
        self.target = target
        self.messageId = messageId
        self.text = text
        self.richFormat = richFormat
        self.effect = effect
        self.dryRun = dryRun
        self.primaryInstance = primaryInstance
    }
}

/// Options controlling `granny messages undo-send`.
public struct MessagesUndoSendOptions: Sendable, Equatable {
    public let target: String
    public let messageId: String
    public let deleteForMe: Bool
    public let dryRun: Bool?
    public let primaryInstance: Bool

    public init(
        target: String,
        messageId: String,
        deleteForMe: Bool = false,
        dryRun: Bool? = nil,
        primaryInstance: Bool = false
    ) {
        self.target = target
        self.messageId = messageId
        self.deleteForMe = deleteForMe
        self.dryRun = dryRun
        self.primaryInstance = primaryInstance
    }
}

/// Options controlling multi-target `mark-read`, `mark-unread`, `mute`, and `unmute`.
public struct MessagesBatchTargetOptions: Sendable, Equatable {
    public let targets: [String]
    public let dryRun: Bool?
    public let primaryInstance: Bool

    public init(targets: [String], dryRun: Bool? = nil, primaryInstance: Bool = false) {
        self.targets = targets
        self.dryRun = dryRun
        self.primaryInstance = primaryInstance
    }
}

/// Options controlling `granny messages notify-anyway`.
public struct MessagesNotifyAnywayOptions: Sendable, Equatable {
    public let target: String
    public let dryRun: Bool?
    public let primaryInstance: Bool

    public init(target: String, dryRun: Bool? = nil, primaryInstance: Bool = false) {
        self.target = target
        self.dryRun = dryRun
        self.primaryInstance = primaryInstance
    }
}

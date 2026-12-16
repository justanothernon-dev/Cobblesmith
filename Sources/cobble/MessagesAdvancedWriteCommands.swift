import ArgumentParser
import Foundation
import SmithCore
import CobbleMessages

struct React: CobbleCommand {
    static let configuration = CommandConfiguration(
        abstract: "Add or remove a Reaction on a Message.",
        discussion: "Reactions: heart, like, dislike, laugh, emphasize, question, or one emoji without a skin tone."
    )
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: cleanup.markRead, action) }
    @Argument(help: "Conversation ID.") var id: String
    @Option(help: "Message ID.") var message: String
    @Option(help: "Reaction name or one emoji.") var reaction: String
    @Flag(help: "Remove this Reaction instead of adding it.") var remove = false
    @OptionGroup var cleanup: MessagesCleanupOption

    func action(callerCwd: String) throws -> WriteAction {
        if remove && cleanup.markRead != nil {
            throw SmithError(code: "usage_error", message: "--mark-read does not apply with --remove.",
                             exitCode: .usageError)
        }
        try MessagesWriteService.requireConversationID(id)
        try MessagesWriteService.requireMessage(message)
        let key = try MessagesWriteService.reactionKey(reaction)
        return .reaction(.init(target: id, messageId: message, reaction: key, remove: remove))
    }
}

struct Edit: CobbleCommand {
    static let configuration = CommandConfiguration(abstract: "Edit a Message you sent.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: nil, action) }
    @Argument(help: "Conversation ID.") var id: String
    @Option(help: "Message ID.") var message: String
    @Option(help: "Replacement text.") var text: String

    func action(callerCwd: String) throws -> WriteAction {
        try MessagesWriteService.requireConversationID(id)
        try MessagesWriteService.requireMessage(message)
        try MessagesWriteService.requireText(text)
        return .edit(.init(target: id, messageId: message, text: text))
    }
}

struct Unsend: CobbleCommand {
    static let configuration = CommandConfiguration(abstract: "Unsend a Message you sent.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: nil, action) }
    @Argument(help: "Conversation ID.") var id: String
    @Option(help: "Message ID.") var message: String

    func action(callerCwd: String) throws -> WriteAction {
        try MessagesWriteService.requireConversationID(id)
        try MessagesWriteService.requireMessage(message)
        return .unsend(.init(target: id, messageId: message))
    }
}

struct Update: CobbleCommand {
    static let configuration = CommandConfiguration(
        abstract: "Set read or Hide Alerts state on Conversations.",
        discussion: "Pass exactly one of --read or --muted; each Conversation ID gets its own Write Receipt."
    )
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: nil, action) }
    @Argument(help: "Conversation IDs.") var ids: [String] = []
    @Option(help: "Mark read (true) or unread (false).") var read: Bool?
    @Option(help: "Hide alerts (true) or show them (false).") var muted: Bool?

    func action(callerCwd: String) throws -> WriteAction {
        let field: MessagesUpdateField
        switch (read, muted) {
        case let (read?, nil): field = .read(read)
        case let (nil, muted?): field = .muted(muted)
        default:
            throw SmithError(code: "usage_error", message: "Pass exactly one of --read or --muted.",
                             exitCode: .usageError, hint: "Run a second update for the other field.")
        }
        let update = MessagesUpdateOptions(targets: ids, field: field)
        try MessagesWriteService.validateUpdate(update)
        return .update(update)
    }
}

struct LoadAttachment: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "load-attachment", abstract: "Download a Message's offloaded attachments to disk.",
        discussion: "Already-local files return downloaded: false without opening Messages."
    )
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: nil, action) }
    @Argument(help: "Conversation ID.") var id: String
    @Option(help: "Message ID whose attachments to load.") var message: String

    func action(callerCwd: String) throws -> WriteAction {
        try MessagesWriteService.requireConversationID(id)
        try MessagesWriteService.requireMessage(message)
        return .loadAttachment(.init(target: id, messageId: message))
    }
}

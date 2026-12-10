import ArgumentParser
import Foundation
import SmithCore
import CobbleMessages

struct MessageContentGuards: ParsableArguments {
    @Option(help: .hidden) var schedule: String?
    @Option(help: .hidden) var account: String?
    @Option(help: .hidden) var effect: String?
    @Flag(help: .hidden) var richFormat = false

    func check() throws {
        if schedule != nil { throw MessagesWriteService.unsupportedSIPOnError(feature: "Scheduled messages") }
        if account != nil { throw MessagesWriteService.unsupportedSIPOnError(feature: "Account selection") }
        if effect != nil { throw MessagesWriteService.unsupportedSIPOnError(feature: "Message effects") }
        if richFormat { throw MessagesWriteService.unsupportedSIPOnError(feature: "Rich formatting") }
    }
}

private struct ConversationArgument: ParsableArguments {
    @Argument(help: "Conversation GUID, Handle, Contact Card name or group title.") var target: String?
    @Option(name: .customLong("to"), help: "Conversation target.") var named: String?

    func resolve() throws -> String {
        guard (target == nil) != (named == nil), let recipient = target ?? named else {
            throw SmithError(code: "usage_error", message: "Specify one target.", exitCode: .usageError)
        }
        return recipient
    }
}

struct Reply: CobbleCommand {
    static let configuration = CommandConfiguration(abstract: "Reply to a Message in its thread.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: flags.markRead, action) }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup private var recipient: ConversationArgument
    @OptionGroup private var guards: MessageContentGuards
    @Option(help: "Target Message ID.") var message: String
    @Option(help: "Reply text.") var text: String?
    @Option(help: "Attachment path.") var file: String?
    @Option(help: "Block if newer incoming Messages arrived.") var expectLatest: String?

    func action(callerCwd: String) throws -> WriteAction {
        try guards.check()
        let target = try recipient.resolve()
        let path = file.map { SmithPaths.resolvePath($0, relativeTo: callerCwd) }
        try MessagesWriteService.validateReply(.init(target: target, messageId: message, text: text,
                                                            filePath: path))
        return .reply(target: target, message: message, text: text, file: path, anchor: expectLatest)
    }
}

struct AccountSelectionGuard: ParsableArguments {
    @Option(help: .hidden) var account: String?

    func check() throws {
        if account != nil { throw MessagesWriteService.unsupportedSIPOnError(feature: "Account selection") }
    }
}

struct ReactionArguments: ParsableArguments {
    @OptionGroup private var recipient: ConversationArgument
    @OptionGroup private var accountGuard: AccountSelectionGuard
    @Option(help: "Target Message ID.") var message: String
    @Option(help: "Required tapback name or one emoji.") var reaction: String?
    @Flag(help: .hidden) var sticker = false

    func action(adding: Bool) throws -> WriteAction {
        try accountGuard.check()
        if sticker { throw MessagesWriteService.unsupportedSIPOnError(feature: "Sticker reactions") }
        guard let reaction else {
            throw SmithError(code: "usage_error", message: "Specify --reaction.", exitCode: .usageError)
        }
        let key = try MessagesWriteService.reactionKey(reaction)
        return .reaction(target: try recipient.resolve(), message: message, key: key, adding: adding)
    }
}

struct React: CobbleCommand {
    static let configuration = CommandConfiguration(abstract: "Add a reaction to a Message.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: flags.markRead, action) }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var arguments: ReactionArguments
    func action(callerCwd: String) throws -> WriteAction { try arguments.action(adding: true) }
}

struct Unreact: CobbleCommand {
    static let configuration = CommandConfiguration(abstract: "Remove a reaction from a Message.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: flags.markRead, action) }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var arguments: ReactionArguments
    func action(callerCwd: String) throws -> WriteAction { try arguments.action(adding: false) }
}

struct Edit: CobbleCommand {
    static let configuration = CommandConfiguration(abstract: "Edit a sent Message.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: flags.markRead, action) }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup private var recipient: ConversationArgument
    @OptionGroup private var accountGuard: AccountSelectionGuard
    @Option(help: "Target Message ID.") var message: String
    @Option(help: "Replacement text.") var text: String
    @Flag(help: .hidden) var richFormat = false
    @Option(help: .hidden) var effect: String?

    func action(callerCwd: String) throws -> WriteAction {
        try accountGuard.check()
        if richFormat { throw MessagesWriteService.unsupportedSIPOnError(feature: "Rich formatting") }
        if effect != nil { throw MessagesWriteService.unsupportedSIPOnError(feature: "Message effects") }
        return .edit(target: try recipient.resolve(), message: message, text: text)
    }
}

struct UndoSend: CobbleCommand {
    static let configuration = CommandConfiguration(abstract: "Undo a sent Message.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: flags.markRead, action) }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup private var recipient: ConversationArgument
    @OptionGroup private var accountGuard: AccountSelectionGuard
    @Option(help: "Target Message ID.") var message: String
    @Flag(help: .hidden) var forMe = false

    func action(callerCwd: String) throws -> WriteAction {
        try accountGuard.check()
        if forMe { throw MessagesWriteService.unsupportedSIPOnError(feature: "Delete for me") }
        return .undoSend(target: try recipient.resolve(), message: message)
    }
}

struct NotifyAnyway: CobbleCommand {
    static let configuration = CommandConfiguration(abstract: "Request notification delivery through Focus.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: flags.markRead, action) }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup private var recipient: ConversationArgument
    @OptionGroup private var accountGuard: AccountSelectionGuard

    func action(callerCwd: String) throws -> WriteAction {
        try accountGuard.check()
        return .notifyAnyway(target: try recipient.resolve())
    }
}

enum BatchWriteVerb: String, Sendable {
    case markRead = "mark-read"
    case markUnread = "mark-unread"
    case mute
    case unmute

    func execute(_ service: MessagesWriteService, options: MessagesBatchTargetOptions) async throws
        -> MessagesWritePage {
        switch self {
        case .markRead: try await service.markRead(options)
        case .markUnread: try await service.markUnread(options)
        case .mute: try await service.mute(options)
        case .unmute: try await service.unmute(options)
        }
    }
}

extension BatchWriteVerb {
    func action(_ accountGuard: AccountSelectionGuard, targets: [String]) throws -> WriteAction {
        try accountGuard.check()
        guard !targets.isEmpty else {
            throw SmithError(code: "usage_error", message: "Specify at least one target.", exitCode: .usageError)
        }
        return .batch(verb: self, targets: targets)
    }
}

struct MarkRead: CobbleCommand {
    static let verb = BatchWriteVerb.markRead
    static let configuration = CommandConfiguration(abstract: "Mark Conversations as read.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: flags.markRead) { _ in try action() } }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var accountGuard: AccountSelectionGuard
    @Argument(help: "Conversation targets.") var targets: [String]

    func action() throws -> WriteAction { try Self.verb.action(accountGuard, targets: targets) }
}

struct MarkUnread: CobbleCommand {
    static let verb = BatchWriteVerb.markUnread
    static let configuration = CommandConfiguration(abstract: "Mark Conversations as unread.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: flags.markRead) { _ in try action() } }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var accountGuard: AccountSelectionGuard
    @Argument(help: "Conversation targets.") var targets: [String]

    func action() throws -> WriteAction { try Self.verb.action(accountGuard, targets: targets) }
}

struct Mute: CobbleCommand {
    static let verb = BatchWriteVerb.mute
    static let configuration = CommandConfiguration(abstract: "Hide alerts for Conversations.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: flags.markRead) { _ in try action() } }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var accountGuard: AccountSelectionGuard
    @Argument(help: "Conversation targets.") var targets: [String]

    func action() throws -> WriteAction { try Self.verb.action(accountGuard, targets: targets) }
}

struct Unmute: CobbleCommand {
    static let verb = BatchWriteVerb.unmute
    static let configuration = CommandConfiguration(abstract: "Restore alerts for Conversations.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: flags.markRead) { _ in try action() } }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var accountGuard: AccountSelectionGuard
    @Argument(help: "Conversation targets.") var targets: [String]

    func action() throws -> WriteAction { try Self.verb.action(accountGuard, targets: targets) }
}

struct LoadAttachment: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "load-attachment", abstract: "Download a Message's offloaded attachments to disk."
    )
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: nil, action) }
    @OptionGroup private var recipient: ConversationArgument
    @Option(help: "Message ID whose attachments to load.") var message: String

    func action(callerCwd: String) throws -> WriteAction {
        let target = try recipient.resolve()
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SmithError(code: "usage_error", message: "Specify a Message ID.", exitCode: .usageError)
        }
        return .loadAttachment(target: target, message: message)
    }
}

struct UnsupportedMessagesWrite: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "rename-group", shouldDisplay: false,
        aliases: ["add-member", "remove-member", "leave-group", "group-photo", "schedule", "delete-for-me"]
    )
    @OptionGroup var options: CobbleOptions
    @Argument(parsing: .captureForPassthrough) var arguments: [String] = []

    var route: CommandRoute {
        .local { _, _ in
            WriteInvocation.errorResult(
                for: MessagesWriteService.unsupportedSIPOnError(feature: "This action")
            )
        }
    }
}

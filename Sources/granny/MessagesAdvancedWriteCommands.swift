import ArgumentParser
import Foundation
import GrannyCore
import GrannyMessages

struct MessageContentGuards: ParsableArguments {
    @Option(help: .hidden) var schedule: String?
    @Option(help: .hidden) var account: String?
    @Option(help: .hidden) var effect: String?
    @Flag(help: .hidden) var richFormat = false

    func check() throws {
        if schedule != nil { throw MessagesAdvancedWriteService.unsupportedSIPOnError(feature: "Scheduled messages") }
        if account != nil { throw MessagesAdvancedWriteService.unsupportedSIPOnError(feature: "Account selection") }
        if effect != nil { throw MessagesAdvancedWriteService.unsupportedSIPOnError(feature: "Message effects") }
        if richFormat { throw MessagesAdvancedWriteService.unsupportedSIPOnError(feature: "Rich formatting") }
    }
}

private struct ConversationArgument: ParsableArguments {
    @Argument(help: "Conversation GUID, Handle or Contact Card name.") var target: String?
    @Option(name: .customLong("to"), help: "Conversation target.") var named: String?

    func resolve() throws -> String {
        guard (target == nil) != (named == nil), let recipient = target ?? named else {
            throw GrannyError(code: "usage_error", message: "Specify one target.", exitCode: .usageError)
        }
        return recipient
    }
}

protocol AdvancedWriteCommand: GrannyCommand {
    var flags: MessagesWriteFlags { get }
    func action() throws -> WriteAction
}

extension AdvancedWriteCommand {
    static var permissionRequirement: CommandPermissionRequirement { .zeroPermission }

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) throws
        -> PermissionHostOneShotResult {
        try WriteInvocation.render {
            try WriteInvocation(action(), flags: flags, direct: options.direct).run()
        }
    }
}

struct Reply: AdvancedWriteCommand {
    static let configuration = CommandConfiguration(abstract: "Reply to a Message in its thread.")
    @OptionGroup var options: GrannyOptions
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup private var recipient: ConversationArgument
    @OptionGroup private var guards: MessageContentGuards
    @Option(help: "Target Message ID.") var message: String
    @Option(help: "Reply text.") var text: String?
    @Option(help: "Attachment path.") var file: String?
    @Option(help: "Block if newer incoming Messages arrived.") var expectLatest: String?

    func action() throws -> WriteAction {
        try guards.check()
        let target = try recipient.resolve()
        let path = file.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        try MessagesAdvancedWriteService.validateReply(.init(target: target, messageId: message, text: text,
                                                            filePath: path))
        return .reply(target: target, message: message, text: text, file: path, anchor: expectLatest)
    }
}

struct AccountSelectionGuard: ParsableArguments {
    @Option(help: .hidden) var account: String?

    func check() throws {
        if account != nil { throw MessagesAdvancedWriteService.unsupportedSIPOnError(feature: "Account selection") }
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
        if sticker { throw MessagesAdvancedWriteService.unsupportedSIPOnError(feature: "Sticker reactions") }
        guard let reaction else {
            throw GrannyError(code: "usage_error", message: "Specify --reaction.", exitCode: .usageError)
        }
        let key = try MessagesAdvancedWriteService.reactionKey(reaction)
        return .reaction(target: try recipient.resolve(), message: message, key: key, adding: adding)
    }
}

struct React: AdvancedWriteCommand {
    static let configuration = CommandConfiguration(abstract: "Add a reaction to a Message.")
    @OptionGroup var options: GrannyOptions
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var arguments: ReactionArguments
    func action() throws -> WriteAction { try arguments.action(adding: true) }
}

struct Unreact: AdvancedWriteCommand {
    static let configuration = CommandConfiguration(abstract: "Remove a reaction from a Message.")
    @OptionGroup var options: GrannyOptions
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var arguments: ReactionArguments
    func action() throws -> WriteAction { try arguments.action(adding: false) }
}

struct Edit: AdvancedWriteCommand {
    static let configuration = CommandConfiguration(abstract: "Edit a sent Message.")
    @OptionGroup var options: GrannyOptions
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup private var recipient: ConversationArgument
    @OptionGroup private var accountGuard: AccountSelectionGuard
    @Option(help: "Target Message ID.") var message: String
    @Option(help: "Replacement text.") var text: String
    @Flag(help: .hidden) var richFormat = false
    @Option(help: .hidden) var effect: String?

    func action() throws -> WriteAction {
        try accountGuard.check()
        if richFormat { throw MessagesAdvancedWriteService.unsupportedSIPOnError(feature: "Rich formatting") }
        if effect != nil { throw MessagesAdvancedWriteService.unsupportedSIPOnError(feature: "Message effects") }
        return .edit(target: try recipient.resolve(), message: message, text: text)
    }
}

struct UndoSend: AdvancedWriteCommand {
    static let configuration = CommandConfiguration(abstract: "Undo a sent Message.")
    @OptionGroup var options: GrannyOptions
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup private var recipient: ConversationArgument
    @OptionGroup private var accountGuard: AccountSelectionGuard
    @Option(help: "Target Message ID.") var message: String
    @Flag(help: .hidden) var forMe = false

    func action() throws -> WriteAction {
        try accountGuard.check()
        if forMe { throw MessagesAdvancedWriteService.unsupportedSIPOnError(feature: "Delete for me") }
        return .undoSend(target: try recipient.resolve(), message: message)
    }
}

struct NotifyAnyway: AdvancedWriteCommand {
    static let configuration = CommandConfiguration(abstract: "Request notification delivery through Focus.")
    @OptionGroup var options: GrannyOptions
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup private var recipient: ConversationArgument
    @OptionGroup private var accountGuard: AccountSelectionGuard

    func action() throws -> WriteAction {
        try accountGuard.check()
        return .notifyAnyway(target: try recipient.resolve())
    }
}

enum BatchWriteVerb: String, Codable {
    case markRead = "mark-read"
    case markUnread = "mark-unread"
    case mute
    case unmute

    func execute(_ service: MessagesAdvancedWriteService, options: MessagesBatchTargetOptions) async throws
        -> MessagesWriteOutput<WriteReceiptItem> {
        switch self {
        case .markRead: try await service.markRead(options)
        case .markUnread: try await service.markUnread(options)
        case .mute: try await service.mute(options)
        case .unmute: try await service.unmute(options)
        }
    }
}

protocol BatchWriteCommand: AdvancedWriteCommand {
    static var verb: BatchWriteVerb { get }
    var accountGuard: AccountSelectionGuard { get }
    var targets: [String] { get }
}

extension BatchWriteCommand {
    func action() throws -> WriteAction {
        try accountGuard.check()
        guard !targets.isEmpty else {
            throw GrannyError(code: "usage_error", message: "Specify at least one target.", exitCode: .usageError)
        }
        return .batch(verb: Self.verb, targets: targets)
    }
}

struct MarkRead: BatchWriteCommand {
    static let verb = BatchWriteVerb.markRead
    static let configuration = CommandConfiguration(abstract: "Mark Conversations as read.")
    @OptionGroup var options: GrannyOptions
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var accountGuard: AccountSelectionGuard
    @Argument(help: "Conversation targets.") var targets: [String]
}

struct MarkUnread: BatchWriteCommand {
    static let verb = BatchWriteVerb.markUnread
    static let configuration = CommandConfiguration(abstract: "Mark Conversations as unread.")
    @OptionGroup var options: GrannyOptions
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var accountGuard: AccountSelectionGuard
    @Argument(help: "Conversation targets.") var targets: [String]
}

struct Mute: BatchWriteCommand {
    static let verb = BatchWriteVerb.mute
    static let configuration = CommandConfiguration(abstract: "Hide alerts for Conversations.")
    @OptionGroup var options: GrannyOptions
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var accountGuard: AccountSelectionGuard
    @Argument(help: "Conversation targets.") var targets: [String]
}

struct Unmute: BatchWriteCommand {
    static let verb = BatchWriteVerb.unmute
    static let configuration = CommandConfiguration(abstract: "Restore alerts for Conversations.")
    @OptionGroup var options: GrannyOptions
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var accountGuard: AccountSelectionGuard
    @Argument(help: "Conversation targets.") var targets: [String]
}

struct UnsupportedMessagesWrite: GrannyCommand {
    static let configuration = CommandConfiguration(
        commandName: "rename-group", shouldDisplay: false,
        aliases: ["add-member", "remove-member", "leave-group", "group-photo", "schedule", "delete-for-me"]
    )
    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission
    @OptionGroup var options: GrannyOptions
    @Argument(parsing: .captureForPassthrough) var arguments: [String] = []

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) throws
        -> PermissionHostOneShotResult {
        try WriteInvocation.render { throw MessagesAdvancedWriteService.unsupportedSIPOnError(feature: "This action") }
    }
}

import ArgumentParser
import Foundation
import SmithCore
import CobbleMessages

struct MessagesCleanupOption: ParsableArguments {
    @Option(help: "Mark the Conversation read after a verified write: true or false (default: messages.autoMarkRead).")
    var markRead: Bool?
}

struct Send: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "send",
        abstract: "Send a file and texts to an existing Conversation.",
        discussion: """
        Sends --file first, then each --text in order. --reply-to quotes that Message's Thread Root on every item. \
        --expect-latest stops before any item if incoming Messages arrived after that Message.
        """
    )
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: cleanup.markRead, action) }
    @Argument(help: "Conversation ID.") var id: String
    @Option(help: "File to send before the texts.") var file: String?
    @Option(name: .customLong("text"), help: "Text item. Repeat for more items.") var texts: [String] = []
    @Option(help: "Message ID to reply to in its thread.") var replyTo: String?
    @Option(help: "Stop if incoming Messages arrived after this Message ID.") var expectLatest: String?
    @OptionGroup var cleanup: MessagesCleanupOption

    func action(callerCwd: String) throws -> WriteAction {
        let path = file.map { SmithPaths.resolvePath($0, relativeTo: callerCwd) }
        let send = MessagesSendOptions(target: id, texts: texts, filePath: path, replyTo: replyTo,
                                       expectLatest: expectLatest)
        try MessagesWriteService.validateSend(send)
        return .send(send)
    }
}

struct New: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "new",
        abstract: "Start a Conversation with phone or email Handles.",
        discussion: "Reuses the one existing Conversation with exactly these members; several stop with candidates."
    )
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: cleanup.markRead, action) }
    @Option(name: .customLong("to"), parsing: .upToNextOption, help: "Recipient phone or email Handles.")
    var recipients: [String]
    @Option(help: "First Message.") var text: String
    @OptionGroup var cleanup: MessagesCleanupOption

    func action(callerCwd: String) throws -> WriteAction {
        let options = MessagesNewOptions(recipients: recipients, text: text)
        _ = try MessagesWriteService.validateCreation(options, normalize: { $0 })
        return .new(options)
    }
}

/// A validated Messages write, built in the caller's process and replayed in the Permission Host.
enum WriteAction: Sendable {
    case send(MessagesSendOptions)
    case new(MessagesNewOptions)
    case reaction(MessagesReactionOptions)
    case edit(MessagesEditOptions)
    case unsend(MessagesUnsendOptions)
    case update(MessagesUpdateOptions)
    case loadAttachment(MessagesLoadAttachmentOptions)
}

struct WriteInvocation: Sendable {
    let action: WriteAction
    /// The explicit `--mark-read` value, else `messages.autoMarkRead`; `nil` for verbs without cleanup.
    let markRead: Bool?

    init(_ action: WriteAction, markRead explicit: Bool?, config: SmithConfig) {
        self.action = action
        switch action {
        case .send, .new: markRead = explicit ?? config.messages.autoMarkRead
        case let .reaction(options): markRead = options.remove ? nil : explicit ?? config.messages.autoMarkRead
        default: markRead = nil
        }
    }

    static func errorResult(for error: any Error) -> PermissionHostOneShotResult {
        SmithRenderer.renderError(error)
    }

    func postDispatchDisconnectResult(_ detail: String) throws -> PermissionHostOneShotResult {
        let hint = "The Permission Host disconnected after receiving this request (\(detail)). "
            + "Inspect Messages before retrying."
        let page = SmithPage(
            results: disconnectedReceipts(hint: hint), hasBatchPartialFailure: true
        )
        return try SmithRenderer.renderList(page)
    }

    /// One uncertain receipt for every planned item: nothing proves which ones reached Messages.
    private func disconnectedReceipts(hint: String) -> [WriteReceiptItem] {
        func uncertain(
            _ target: String?, message: String? = nil, kind: String? = nil, read: Bool? = nil, muted: Bool? = nil
        ) -> WriteReceiptItem {
            WriteReceiptItem(conversationId: target, status: "uncertain", retrySafe: false, targetMessageId: message,
                             warning: "write_host_disconnected", hint: hint,
                             nextCommand: target.map(MessagesFormatting.getCommand(for:)), itemKind: kind,
                             read: read, muted: muted)
        }
        switch action {
        case let .send(options):
            let kinds = (options.filePath == nil ? [] : ["file"]) + options.texts.map { _ in "text" }
            return kinds.map { uncertain(options.target, message: options.replyTo, kind: $0) }
        case let .new(options):
            let handle = options.recipients.first.map(MessagesFormatting.shellQuoted) ?? ""
            return [WriteReceiptItem(status: "uncertain", retrySafe: false, warning: "write_host_disconnected",
                                     hint: hint, nextCommand: "cobble messages list --with \(handle)")]
        case let .reaction(options): return [uncertain(options.target, message: options.messageId)]
        case let .edit(options): return [uncertain(options.target, message: options.messageId)]
        case let .unsend(options): return [uncertain(options.target, message: options.messageId)]
        case let .loadAttachment(options):
            // A lost load-attachment receipt omits downloaded: nothing proves whether bytes arrived.
            return [uncertain(options.target, message: options.messageId)]
        case let .update(options):
            let (read, muted): (Bool?, Bool?) = switch options.field {
            case let .read(value): (value, nil)
            case let .muted(value): (nil, value)
            }
            return options.targets.map { uncertain($0, read: read, muted: muted) }
        }
    }

    func execute(_ service: MessagesWriteService) async throws -> PermissionHostOneShotResult {
        let output: MessagesWritePage
        switch action {
        case let .send(options):
            output = try await service.send(.init(
                target: options.target, texts: options.texts, filePath: options.filePath, replyTo: options.replyTo,
                markRead: markRead, expectLatest: options.expectLatest
            ))
        case let .new(options):
            output = try await service.createConversation(.init(recipients: options.recipients, text: options.text,
                                                                markRead: markRead))
        case let .reaction(options):
            output = try await service.react(.init(target: options.target, messageId: options.messageId,
                                                   reaction: options.reaction, remove: options.remove,
                                                   markRead: markRead))
        case let .edit(options): output = try await service.edit(options)
        case let .unsend(options): output = try await service.unsend(options)
        case let .update(options): output = try await service.update(options)
        case let .loadAttachment(options): output = try await service.loadAttachment(options)
        }
        return try SmithRenderer.renderList(output)
    }
}

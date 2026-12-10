import ArgumentParser
import Foundation
import SmithCore
import CobbleMessages

struct MessagesWriteFlags: ParsableArguments {
    @Flag(inversion: .prefixedNo, help: "Clear unread state after a verified write.")
    var markRead: Bool?
}

struct Send: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "send", abstract: "Send text or a file.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: flags.markRead, action) }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var guards: MessageContentGuards
    @Argument(help: "Conversation GUID, Handle, Contact Card name or group title.") var target: String?
    @Option(name: .customLong("to"), help: "Conversation target.") var namedTarget: String?
    @Option(name: .customLong("text"), help: "Text item. Repeat for additional items.") var texts: [String] = []
    @Option(help: "File to send before the texts.") var file: String?
    @Option(help: "Block if incoming Messages arrived after this Message ID.") var expectLatest: String?

    func action(callerCwd: String) throws -> WriteAction {
        try guards.check()
        guard (target == nil) != (namedTarget == nil), let recipient = target ?? namedTarget else {
            throw SmithError(code: "usage_error", message: "Specify one target.", exitCode: .usageError)
        }
        let path = file.map { SmithPaths.resolvePath($0, relativeTo: callerCwd) }
        try MessagesWriteService.validateSend(.init(target: recipient, texts: texts, filePath: path))
        return .send(target: recipient, texts: texts, file: path, anchor: expectLatest)
    }
}

struct New: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "new", abstract: "Start a Conversation.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, markRead: flags.markRead, action) }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var guards: MessageContentGuards
    @Option(name: .customLong("to"), parsing: .upToNextOption, help: "Recipient Handles or Contact Card names.")
    var recipients: [String]
    @Option(help: "First Message.") var text: String
    @Option(help: .hidden) var title: String?
    @Option(help: .hidden) var name: String?

    func action(callerCwd: String) throws -> WriteAction {
        try guards.check()
        // SIP-on refusal runs here, in preflight, so it wins over --direct and host routing.
        if title != nil || name != nil {
            throw MessagesWriteService.unsupportedSIPOnError(feature: "Setting a Conversation title")
        }
        try MessagesWriteService.validateCreation(MessagesNewOptions(recipients: recipients, text: text))
        return .new(recipients: recipients, text: text)
    }
}

enum WriteAction: Sendable {
    case send(target: String, texts: [String], file: String?, anchor: String?)
    case new(recipients: [String], text: String)

    case reply(target: String, message: String, text: String?, file: String?, anchor: String?)
    case reaction(target: String, message: String, key: String, adding: Bool)
    case edit(target: String, message: String, text: String)
    case undoSend(target: String, message: String)
    case batch(verb: BatchWriteVerb, targets: [String])
    case notifyAnyway(target: String)
    case loadAttachment(target: String, message: String)

    var name: String {
        switch self {
        case .send: "send"
        case .new: "new"
        case .reply: "reply"
        case let .reaction(_, _, _, adding): adding ? "react" : "unreact"
        case .edit: "edit"
        case .undoSend: "undo-send"
        case let .batch(verb, _): verb.rawValue
        case .notifyAnyway: "notify-anyway"
        case .loadAttachment: "load-attachment"
        }
    }
}

struct WriteInvocation: Sendable {
    let action: WriteAction
    let markRead: Bool

    init(_ action: WriteAction, markRead: Bool?, config: SmithConfig) {
        self.action = action
        self.markRead = markRead ?? config.messages.autoMarkRead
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

    private func disconnectedReceipts(hint: String) -> [WriteReceiptItem] {
        switch action {
        case let .send(target, texts, file, _):
            let kinds = (file == nil ? [] : ["file"]) + texts.map { _ in "text" }
            return kinds.map { kind in
                WriteReceiptItem(conversationId: target, status: "uncertain", retrySafe: false,
                                 warning: "write_host_disconnected", hint: hint,
                                 nextCommand: Self.threadNextCommand(target), itemKind: kind)
            }
        case .new:
            return [WriteReceiptItem(status: "uncertain", retrySafe: false, warning: "write_host_disconnected",
                                     hint: hint, nextCommand: "cobble messages recent")]
        case let .reply(target, message, _, _, _),
             let .reaction(target, message, _, _),
             let .edit(target, message, _),
             let .undoSend(target, message),
             let .loadAttachment(target, message):
            // A lost load-attachment receipt omits downloaded: nothing proves whether bytes arrived.
            return [WriteReceiptItem(conversationId: target, status: "uncertain", retrySafe: false,
                                     targetMessageId: message, warning: "write_host_disconnected", hint: hint,
                                     nextCommand: Self.threadNextCommand(target))]
        case let .batch(_, targets):
            return targets.map { target in
                WriteReceiptItem(conversationId: target, status: "uncertain", retrySafe: false,
                                 warning: "write_host_disconnected", hint: hint,
                                 nextCommand: Self.threadNextCommand(target))
            }
        case let .notifyAnyway(target):
            return [WriteReceiptItem(conversationId: target, status: "uncertain", retrySafe: false,
                                     warning: "write_host_disconnected", hint: hint,
                                     nextCommand: Self.threadNextCommand(target))]
        }
    }

    private static func threadNextCommand(_ target: String) -> String {
        let quoted = "'" + target.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "cobble messages thread \(quoted)"
    }

    func execute(_ service: MessagesWriteService) async throws -> PermissionHostOneShotResult {
        let output: MessagesWritePage
        switch action {
        case let .send(target, texts, file, anchor):
            output = try await service.send(.init(target: target, texts: texts, filePath: file, markRead: markRead,
                                                  expectLatest: anchor))
        case let .new(recipients, text):
            output = try await service.createConversation(.init(recipients: recipients, text: text,
                                                                markRead: markRead))
        case let .reply(target, message, text, file, anchor):
            output = try await service.reply(.init(target: target, messageId: message, text: text, filePath: file,
                                                   markRead: markRead, expectLatest: anchor))
        case let .reaction(target, message, key, adding):
            let options = MessagesReactionOptions(target: target, messageId: message, reaction: key,
                                                  markRead: markRead)
            output = try await (adding ? service.react(options) : service.unreact(options))
        case let .edit(target, message, text):
            output = try await service.edit(.init(target: target, messageId: message, text: text))
        case let .undoSend(target, message):
            output = try await service.undoSend(.init(target: target, messageId: message))
        case let .batch(verb, targets):
            output = try await verb.execute(service, options: MessagesBatchTargetOptions(targets: targets))
        case let .notifyAnyway(target):
            output = try await service.notifyAnyway(.init(target: target))
        case let .loadAttachment(target, message):
            output = try await service.loadAttachment(.init(target: target, messageId: message))
        }
        return try SmithRenderer.renderList(output)
    }
}

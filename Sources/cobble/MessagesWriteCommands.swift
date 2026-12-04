import ArgumentParser
import Foundation
import SmithCore
import CobbleMessages

private struct SecondaryMessagesErrorEnvelope: Encodable, Sendable, SmithJSONModel {
    static let preservedFalseKeys: Set<String> = ["local", "retrySafe"]
    static let preservedEmptyArrayKeys: Set<String> = ["handles"]
    let error: SmithErrorPayload
}

struct MessagesWriteFlags: ParsableArguments {
    @Flag(inversion: .prefixedNo, help: "Preview the write without sending.")
    var dryRun: Bool?
    @Flag(inversion: .prefixedNo, help: "Clear unread state after a verified write.")
    var markRead: Bool?
    @Flag(help: "Use the primary Messages instance.")
    var primaryInstance = false
}

struct Send: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "send", abstract: "Send text or a file.")
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .messagesWrite(self, flags, action) }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var guards: MessageContentGuards
    @Argument(help: "Conversation GUID, Handle or Contact Card name.") var target: String?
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
    var route: CommandRoute { .messagesWrite(self, flags, action) }
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var guards: MessageContentGuards
    @Option(name: .customLong("to"), parsing: .upToNextOption, help: "Recipient Handles or Contact Card names.")
    var recipients: [String]
    @Option(help: "First Message.") var text: String
    @Option(help: .hidden) var title: String?
    @Option(help: .hidden) var name: String?

    func action(callerCwd: String) throws -> WriteAction {
        try guards.check()
        let creation = MessagesNewOptions(recipients: recipients, text: text, title: title, name: name)
        try MessagesWriteService.validateCreation(creation)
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
        }
    }
}

struct WriteInvocation: Sendable {
    let action: WriteAction
    let primary: Bool
    let dryRun: Bool
    let markRead: Bool
    let full: Bool

    init(_ action: WriteAction, flags: MessagesWriteFlags, config: SmithConfig, full: Bool = false) {
        self.action = action
        let envPrimary = ProcessInfo.processInfo.environment["COBBLE_MESSAGES_PRIMARY_INSTANCE"] == "1"
        primary = flags.primaryInstance || config.messages.primaryInstance || envPrimary
        dryRun = flags.dryRun ?? config.messages.defaultDryRun
        markRead = flags.markRead ?? config.messages.autoMarkRead
        self.full = full
    }

    static func errorResult(for error: any Error) -> PermissionHostOneShotResult {
        let failure = error as? SmithError
            ?? SmithError(code: "write_host_error", message: error.localizedDescription)
        let envelope = SecondaryMessagesErrorEnvelope(error: failure.payload)
        let stdout = (try? SmithJSON.encodeToString(envelope)) ?? "{}"
        return .init(exitCode: failure.exitCode.rawValue, stdout: Data((stdout + "\n").utf8), stderr: Data())
    }

    func postDispatchDisconnectResult(_ detail: String) throws -> PermissionHostOneShotResult {
        let meta = SmithMeta(command: "messages \(action.name)", dryRun: false)
        let hint = "The Permission Host disconnected after receiving this request (\(detail)). "
            + "Inspect Messages before retrying."
        let receipts = disconnectedReceipts(hint: hint)
        let envelope = SmithResponseEnvelope(meta: meta, results: receipts)
        let json = try SmithJSON.encodeToString(envelope, full: full)
        return .init(exitCode: SmithExitCode.runtimeOrUncertainFailure.rawValue,
                     stdout: Data((json + "\n").utf8), stderr: Data())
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
             let .undoSend(target, message):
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

    func execute(_ service: MessagesWriteService, advanced: MessagesAdvancedWriteService) async throws
        -> PermissionHostOneShotResult {
        let output: MessagesWriteOutput<WriteReceiptItem>
        switch action {
        case let .send(target, texts, file, anchor):
            output = try await service.send(.init(target: target, texts: texts, filePath: file, dryRun: dryRun,
                                                  markRead: markRead, expectLatest: anchor, primaryInstance: primary))
        case let .new(recipients, text):
            output = try await service.createConversation(.init(recipients: recipients, text: text, dryRun: dryRun,
                                                                markRead: markRead, primaryInstance: primary))
        case let .reply(target, message, text, file, anchor):
            output = try await advanced.reply(.init(target: target, messageId: message, text: text, filePath: file,
                                                    dryRun: dryRun, markRead: markRead, expectLatest: anchor))
        case let .reaction(target, message, key, adding):
            let options = MessagesReactionOptions(target: target, messageId: message, reaction: key,
                                                  dryRun: dryRun, markRead: markRead)
            output = try await (adding ? advanced.react(options) : advanced.unreact(options))
        case let .edit(target, message, text):
            output = try await advanced.edit(.init(target: target, messageId: message, text: text, dryRun: dryRun))
        case let .undoSend(target, message):
            output = try await advanced.undoSend(.init(target: target, messageId: message, dryRun: dryRun))
        case let .batch(verb, targets):
            let options = MessagesBatchTargetOptions(targets: targets, dryRun: dryRun)
            output = try await verb.execute(advanced, options: options)
        case let .notifyAnyway(target):
            output = try await advanced.notifyAnyway(.init(target: target, dryRun: dryRun))
        }
        let envelope = SmithResponseEnvelope(meta: output.meta, results: output.results)
        let json = try SmithJSON.encodeToString(envelope, full: full)
        return .init(exitCode: output.exitCode.rawValue, stdout: Data((json + "\n").utf8), stderr: Data())
    }
}

import ArgumentParser
import Foundation
import GrannyCore
import GrannyMessages

private let receiptBooleans: Set<String> = ["markedRead", "retrySafe", "created", "wasRunning"]

struct MessagesWriteFlags: ParsableArguments {
    @Flag(inversion: .prefixedNo, help: "Preview the write without sending.")
    var dryRun: Bool?
    @Flag(inversion: .prefixedNo, help: "Clear unread state after a verified write.")
    var markRead: Bool?
    @Flag(help: "Use the primary Messages instance.")
    var primaryInstance = false
}

struct Send: GrannyCommand {
    static let configuration = CommandConfiguration(commandName: "send", abstract: "Send text or a file.")
    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission
    @OptionGroup var options: GrannyOptions
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var guards: MessageContentGuards
    @Argument(help: "Conversation GUID, Handle or Contact Card name.") var target: String?
    @Option(name: .customLong("to"), help: "Conversation target.") var namedTarget: String?
    @Option(name: .customLong("text"), help: "Text item. Repeat for additional items.") var texts: [String] = []
    @Option(help: "File to send before the texts.") var file: String?
    @Option(help: "Block if incoming Messages arrived after this Message ID.") var expectLatest: String?

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) throws
        -> PermissionHostOneShotResult {
        try WriteInvocation.render {
            try guards.check()
            guard (target == nil) != (namedTarget == nil), let recipient = target ?? namedTarget else {
                throw GrannyError(code: "usage_error", message: "Specify one target.", exitCode: .usageError)
            }
            let path = file.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            try MessagesWriteService.validateSend(.init(target: recipient, texts: texts, filePath: path))
            let action = WriteAction.send(target: recipient, texts: texts, file: path, anchor: expectLatest)
            return try WriteInvocation(action, flags: flags, direct: options.direct).run()
        }
    }
}

struct New: GrannyCommand {
    static let configuration = CommandConfiguration(commandName: "new", abstract: "Start a Conversation.")
    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission
    @OptionGroup var options: GrannyOptions
    @OptionGroup var flags: MessagesWriteFlags
    @OptionGroup var guards: MessageContentGuards
    @Option(name: .customLong("to"), parsing: .upToNextOption, help: "Recipient Handles or Contact Card names.")
    var recipients: [String]
    @Option(help: "First Message.") var text: String
    @Option(help: .hidden) var title: String?
    @Option(help: .hidden) var name: String?

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) throws
        -> PermissionHostOneShotResult {
        try WriteInvocation.render {
            try guards.check()
            let creation = MessagesNewOptions(recipients: recipients, text: text, title: title, name: name)
            try MessagesWriteService.validateCreation(creation)
            let action = WriteAction.new(recipients: recipients, text: text)
            return try WriteInvocation(action, flags: flags, direct: options.direct).run()
        }
    }
}

struct StopHost: GrannyCommand {
    static let configuration = CommandConfiguration(commandName: "stop-host", abstract: "Stop the warm write host.")
    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission
    @OptionGroup var options: GrannyOptions

    @Flag(help: "Stop the host immediately, even during a stalled write.") var force = false
    @Flag(help: "Quit and reopen Messages after stopping the host.") var restartMessages = false

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) throws
        -> PermissionHostOneShotResult {
        try WriteInvocation.render {
            let result = try MessagesAsyncBridge.run {
                try await MessagesWriteHostClient(paths: .default()).stopHostAsync(force: force,
                                                                                   restartMessages: restartMessages)
            }
            let envelope = GrannyResponseEnvelope(meta: GrannyMeta(command: "messages stop-host"), results: [result])
            let json = try GrannyJSON.encodeToString(envelope, preservingFalseFor: receiptBooleans)
            return .init(exitCode: 0, stdout: Data((json + "\n").utf8), stderr: Data())
        }
    }
}

enum WriteAction: Codable {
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

    var previewArguments: [String] {
        var arguments = ["messages", name, "--dry-run"]
        switch self {
        case let .send(target, texts, file, anchor):
            arguments += ["--to=\(target)"] + texts.map { "--text=\($0)" }
            if let file { arguments.append("--file=\(file)") }
            if let anchor { arguments.append("--expect-latest=\(anchor)") }
        case let .new(recipients, text):
            arguments += recipients.flatMap { ["--to", $0] } + ["--text=\(text)"]
        case let .reply(target, message, text, file, anchor):
            arguments += ["--to=\(target)", "--message=\(message)"]
            if let text { arguments.append("--text=\(text)") }
            if let file { arguments.append("--file=\(file)") }
            if let anchor { arguments.append("--expect-latest=\(anchor)") }
        case let .reaction(target, message, key, _):
            arguments += ["--to=\(target)", "--message=\(message)", "--reaction=\(key)"]
        case let .edit(target, message, text):
            arguments += ["--to=\(target)", "--message=\(message)", "--text=\(text)"]
        case let .undoSend(target, message):
            arguments += ["--to=\(target)", "--message=\(message)"]
        case let .batch(_, targets):
            arguments += ["--"] + targets
        case let .notifyAnyway(target):
            arguments.append("--to=\(target)")
        }
        return arguments
    }
}

struct WriteInvocation: Codable, Sendable {
    let action: WriteAction
    let primary: Bool
    let direct: Bool
    let dryRun: Bool
    let markRead: Bool

    init(_ action: WriteAction, flags: MessagesWriteFlags, direct: Bool?) throws {
        let config = try GrannyConfigLoader.load()
        self.action = action
        let environment = ProcessInfo.processInfo.environment
        primary = flags.primaryInstance || environment["GRANNY_MESSAGES_PRIMARY_INSTANCE"] == "1"
        self.direct = direct ?? config.direct
        dryRun = flags.dryRun ?? config.messages.defaultDryRun
        markRead = flags.markRead ?? config.messages.autoMarkRead
    }

    static func render(_ body: () throws -> PermissionHostOneShotResult) throws -> PermissionHostOneShotResult {
        do { return try body() } catch { return WriteHostWireResponse(error: error).cliResult }
    }

    func run() throws -> PermissionHostOneShotResult {
        if dryRun {
            let request = PermissionHostRequest(requirement: .requiresPermissionHost(.oneShot), directFlag: direct,
                                                context: .current(), arguments: action.previewArguments)
            return try PermissionHostDispatcher().dispatchOneShot(request: request) {
                let runtime = LiveWriteHostRuntime()
                // Previews only query the database. Use a single primary read-only session in this process.
                let engine = LiveBeeperMessagesWriteEngine(primaryInstance: true, runtime: runtime)
                let service = MessagesWriteService(writeEngine: engine, readEngine: LiveBeeperMessagesEngine(),
                                                   runtime: runtime)
                let advanced = MessagesAdvancedWriteService(writeEngine: engine, readEngine: engine, runtime: runtime)
                return try MessagesAsyncBridge.run {
                    do {
                        let result = try await execute(service, advanced: advanced)
                        await LiveBeeperMessagesEngine.shutdown()
                        return result.cliResult
                    } catch {
                        await LiveBeeperMessagesEngine.shutdown()
                        throw error
                    }
                }
            }
        }
        let client = MessagesWriteHostClient(paths: .default())
        let request = WriteHostWireRequest(action: action.name, payload: try JSONEncoder().encode(self))
        try startIfNeeded(client)
        do {
            return try client.send(request).cliResult
        } catch let error as GrannyError where error.code == "write_host_mode_mismatch" {
            // Beeper caches its controller for the lifetime of the process. No dispatch occurred.
            _ = try client.stopHost()
            try startIfNeeded(client)
            do {
                return try client.send(request).cliResult
            } catch let disconnect as WriteHostPostDispatchDisconnectError {
                return try postDispatchDisconnectResult(disconnect)
            }
        } catch let disconnect as WriteHostPostDispatchDisconnectError {
            return try postDispatchDisconnectResult(disconnect)
        }
    }

    private func postDispatchDisconnectResult(
        _ error: WriteHostPostDispatchDisconnectError
    ) throws -> PermissionHostOneShotResult {
        let meta = GrannyMeta(command: "messages \(action.name)", dryRun: false)
        let hint = "The write host disconnected after receiving this request (\(error.detail)). "
            + "Inspect Messages before retrying."
        let receipts = disconnectedReceipts(hint: hint)
        let envelope = GrannyResponseEnvelope(meta: meta, results: receipts)
        let json = try GrannyJSON.encodeToString(envelope, preservingFalseFor: receiptBooleans)
        return .init(exitCode: GrannyExitCode.runtimeOrUncertainFailure.rawValue,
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
                                     hint: hint, nextCommand: "granny messages recent")]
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
        return "granny messages thread \(quoted)"
    }

    private func startIfNeeded(_ client: MessagesWriteHostClient) throws {
        guard try !client.isListening() else { return }
        let process = Process()
        var arguments = ["messages", "serve-write-host"]
        if primary { arguments.append("--primary-instance") }
        if direct {
            arguments.append("--direct")
            process.executableURL = Bundle.main.executableURL
        } else {
            let context = PermissionHostContext.current()
            let bundle = Bundle.main.bundleURL
            let app = bundle.pathExtension == "app" ? bundle : context.installedAppBundleURL
            guard let app, FileManager.default.fileExists(atPath: app.path) else {
                throw GrannyError(code: "permission_host_missing", message: "Install Granny.app or use --direct.",
                                 exitCode: .permissionOrGuardBlocked, retrySafe: true)
            }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            let home = GrannyPaths.homeDirectoryURL().path
            let primarySetting = "GRANNY_MESSAGES_PRIMARY_INSTANCE=\(primary ? 1 : 0)"
            arguments = ["-n", app.path, "--env", "HOME=\(home)", "--env", primarySetting, "--args"] + arguments
        }
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            if try client.isListening() { return }
            Thread.sleep(forTimeInterval: 0.025)
        } while ContinuousClock.now < deadline
        throw GrannyError(code: "write_host_unavailable", message: "The write host did not become ready.",
                         exitCode: .permissionOrGuardBlocked, retrySafe: true, hint: "Check Granny.app and try again.")
    }

    func execute(_ service: MessagesWriteService, advanced: MessagesAdvancedWriteService) async throws
        -> WriteHostWireResponse {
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
        let envelope = GrannyResponseEnvelope(meta: output.meta, results: output.results)
        let json = try GrannyJSON.encodeToString(envelope, preservingFalseFor: receiptBooleans)
        return .init(exitCode: output.exitCode.rawValue, stdout: json)
    }
}

private extension WriteHostWireResponse {
    var cliResult: PermissionHostOneShotResult {
        .init(exitCode: exitCode, stdout: Data((stdout + "\n").utf8), stderr: Data())
    }
}

struct ServeWriteHost: GrannyCommand {
    static let configuration = CommandConfiguration(commandName: "serve-write-host", shouldDisplay: false)
    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission
    @OptionGroup var options: GrannyOptions
    @Flag var primaryInstance = false

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) async throws
        -> PermissionHostOneShotResult {
        let paths = WriteHostPaths.default()
        let runtime = LiveWriteHostRuntime(paths: paths)
        let envPrimary = ProcessInfo.processInfo.environment["GRANNY_MESSAGES_PRIMARY_INSTANCE"] == "1"
        let primary = primaryInstance || envPrimary
        let direct = options.direct == true
        let engine = LiveBeeperMessagesWriteEngine(primaryInstance: primary, runtime: runtime)
        let service = MessagesWriteService(writeEngine: engine, readEngine: engine, runtime: runtime)
        let advanced = MessagesAdvancedWriteService(writeEngine: engine, readEngine: engine, runtime: runtime)
        let server = MessagesWriteHostServer(
            paths: paths, runtime: runtime, primaryInstance: primary,
            idleTimeoutSeconds: try GrannyConfigLoader.load().resolvedWriteHostIdleSeconds,
            onDisposeThrowing: { try await engine.dispose() },
            handler: { request in
                do {
                    let invocation = try JSONDecoder().decode(WriteInvocation.self, from: request.payload)
                    guard invocation.action.name == request.action else { throw POSIXError(.EINVAL) }
                    guard invocation.primary == primary, invocation.direct == direct else {
                        throw GrannyError(code: "write_host_mode_mismatch", message: "Host mode differs.",
                                         exitCode: .permissionOrGuardBlocked, retrySafe: true)
                    }
                    return try await invocation.execute(service, advanced: advanced)
                } catch {
                    return .init(error: error)
                }
            }
        )
        try server.start()
        // Suspend under async main until stop-host or the idle timer fires; main-actor work stays serviced.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            server.whenStopped { continuation.resume() }
        }
        _ = server
        return .init(exitCode: 0, stdout: Data(), stderr: Data())
    }
}

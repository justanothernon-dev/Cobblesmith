import AppKit
import ArgumentParser
import Foundation
import GrannyCore

struct GrannyOptions: ParsableArguments {
    @Flag(
        inversion: .prefixedNo,
        help: "Run directly in-process instead of routing through the Permission Host."
    )
    var direct: Bool?
}

protocol GrannyCommand: ParsableCommand {
    static var permissionRequirement: CommandPermissionRequirement { get }
    var permissionRequirement: CommandPermissionRequirement { get }
    /// Arguments to relaunch in the Permission Host with, when the parsed ones depend on the caller's directory.
    var argumentsForPermissionHost: [String]? { get }
    var options: GrannyOptions { get }
    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) async throws -> PermissionHostOneShotResult
}

/// Implemented by long-running streaming subcommands such as `granny messages watch`.
protocol GrannyStreamingCommand: GrannyCommand {
    func runStreaming(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        emit: @escaping @Sendable (String) -> Void
    ) throws -> Int32
}

extension GrannyCommand {
    static var permissionRequirement: CommandPermissionRequirement { .requiresPermissionHost(.oneShot) }

    var permissionRequirement: CommandPermissionRequirement { Self.permissionRequirement }

    var argumentsForPermissionHost: [String]? { nil }

    func render<Meta, Item>(
        meta: Meta, results: [Item], exitCode: GrannyExitCode,
        preservingFalseFor falseKeys: Set<String>, preservingEmptyArraysFor arrayKeys: Set<String>
    ) throws -> PermissionHostOneShotResult where Meta: Encodable & Sendable, Item: Encodable & Sendable {
        let json = try GrannyJSON.encodeToString(
            GrannyEnvelope(meta: meta, results: results), preservingFalseFor: falseKeys,
            preservingEmptyArraysFor: arrayKeys
        )
        return PermissionHostOneShotResult(
            exitCode: exitCode.rawValue, stdout: Data((json + "\n").utf8), stderr: Data()
        )
    }

    func response<Item: Encodable & Sendable>(
        _ results: [Item],
        commandName: String? = nil,
        contactsAccess: ContactsAccessStatus? = nil,
        partialFailure: Bool = false,
        preservingFalseFor keys: Set<String> = [],
        preservingEmptyFor emptyKeys: Set<String> = []
    ) throws -> PermissionHostOneShotResult {
        let meta = GrannyMeta(
            command: commandName ?? Self.configuration.commandName ?? "granny",
            version: GrannyCore.version,
            commit: GrannyCore.buildCommit,
            contactsAccess: contactsAccess?.rawValue,
            partialFailure: partialFailure
        )
        let envelope = GrannyResponseEnvelope(meta: meta, results: results)
        let output = try GrannyJSON.encodeToString(
            envelope,
            preservingFalseFor: keys,
            preservingEmptyFor: emptyKeys
        )
        let exitCode = partialFailure ? GrannyExitCode.genericFailure.rawValue : GrannyExitCode.success.rawValue
        return PermissionHostOneShotResult(exitCode: exitCode, stdout: Data((output + "\n").utf8), stderr: Data())
    }
}

extension GrannyStreamingCommand {
    static var permissionRequirement: CommandPermissionRequirement { .requiresPermissionHost(.streaming) }

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) throws -> PermissionHostOneShotResult {
        let code = try runStreaming(executionMode: executionMode, environment: environment) { line in
            FileHandle.standardOutput.write(Data((line + "\n").utf8))
        }
        return PermissionHostOneShotResult(exitCode: code, stdout: Data(), stderr: Data())
    }
}

@main
struct Granny: GrannyCommand {
    static let configuration = CommandConfiguration(
        commandName: "granny",
        abstract: "Agent-first macOS integration CLI for Apple apps and media.",
        version: "\(GrannyCore.version) (\(GrannyCore.buildCommit))",
        subcommands: [
            Doctor.self,
            Authorize.self,
            Messages.self,
            Transcribe.self,
            Memos.self,
            CalendarCLI.self,
            ContactsCLI.self,
            StopPermissionHost.self,
            ServePermissionHost.self
        ]
    )

    @OptionGroup var options: GrannyOptions

    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission
    private static let callerTTYArgument = "--_granny-caller-tty"

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) throws -> PermissionHostOneShotResult {
        try response([String]())
    }

    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let trampolined = await PermissionHostTrampolineChild.handleIfTrampolined(
            arguments: arguments,
            execute: dispatchTrampolined
        )
        if let trampolined {
            Foundation.exit(trampolined)
        }
        let result = await dispatch(arguments: arguments)
        FileHandle.standardOutput.write(result.stdout)
        FileHandle.standardError.write(result.stderr)
        Foundation.exit(result.exitCode)
    }

    private static func dispatchTrampolined(
        arguments: [String],
        emit: @escaping @Sendable (String) -> Void
    ) async -> PermissionHostOneShotResult {
        // LaunchServices does not forward the caller's terminal descriptors.
        let callerTTY = arguments.last == callerTTYArgument && Bundle.main.bundleURL.pathExtension == "app"
        let commandArguments = callerTTY ? Array(arguments.dropLast()) : arguments
        return await dispatch(
            arguments: commandArguments, isTrampolined: true, callerTTY: callerTTY, streamEmit: emit
        )
    }

    private static func dispatch(
        arguments: [String],
        isTrampolined: Bool = false,
        callerTTY: Bool = false,
        streamEmit: (@Sendable (String) -> Void)? = nil
    ) async -> PermissionHostOneShotResult {
        do {
            var parsed = try parseAsRoot(arguments)
            guard let command = parsed as? any GrannyCommand else {
                // ArgumentParser's built-in help command throws a clean exit with the selected help text.
                try parsed.run()
                return PermissionHostOneShotResult(exitCode: 0, stdout: Data(), stderr: Data())
            }
            let environment = LiveSystemEnvironment(callerInteractiveTTYOverride: callerTTY ? true : nil)
            let requiresInteractiveTTY = command is Authorize
            if requiresInteractiveTTY {
                try AuthorizeService(environment: environment).requireInteractiveTTY()
            }
            if isTrampolined {
                if let streaming = command as? any GrannyStreamingCommand, let streamEmit {
                    let exitCode = try streaming.runStreaming(
                        executionMode: .permissionHost,
                        environment: environment,
                        emit: streamEmit
                    )
                    return PermissionHostOneShotResult(exitCode: exitCode, stdout: Data(), stderr: Data())
                }
                return try await command.rendered(executionMode: .permissionHost, environment: environment)
            }

            let requirement = command.permissionRequirement
            let config = requirement == .zeroPermission ? GrannyConfig.default : try GrannyConfigLoader.load()
            let hostArguments = command.argumentsForPermissionHost ?? arguments
            let request = PermissionHostRequest(
                requirement: requirement,
                directOverride: command.options.direct,
                config: config,
                context: .current(),
                arguments: requiresInteractiveTTY ? hostArguments + [callerTTYArgument] : hostArguments
            )
            let executionMode: DoctorExecutionMode = request.context.isRunningInsidePermissionHost
                && !request.directFlag ? .permissionHost : .direct
            if let streaming = command as? any GrannyStreamingCommand {
                let exitCode = try PermissionHostDispatcher().dispatchStreaming(
                    request: request,
                    onLine: { line in FileHandle.standardOutput.write(Data((line + "\n").utf8)) },
                    inProcess: { emit in
                        try streaming.runStreaming(executionMode: executionMode, environment: environment, emit: emit)
                    }
                )
                return PermissionHostOneShotResult(exitCode: exitCode, stdout: Data(), stderr: Data())
            }
            return try await PermissionHostDispatcher().dispatchOneShot(request: request) {
                try await command.rendered(executionMode: executionMode, environment: environment)
            }
        } catch {
            return result(for: error)
        }
    }

    /// Help and version text go to stdout with exit 0; validation and runtime failures become a plain `{error}`
    /// JSON envelope on stdout with their mapped exit code.
    private static func result(for error: any Error) -> PermissionHostOneShotResult {
        if error is GrannyError {
            return PermissionHostOneShotResult(error: error)
        }
        let parserExitCode = exitCode(for: error)
        let message = fullMessage(for: error)
        if parserExitCode == .success {
            let text = Data((message.isEmpty ? "" : message + "\n").utf8)
            return PermissionHostOneShotResult(exitCode: GrannyExitCode.success.rawValue, stdout: text, stderr: Data())
        }
        if parserExitCode == .validationFailure {
            let cleaned = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return PermissionHostOneShotResult(
                error: GrannyError(
                    code: "usage_error",
                    message: cleaned.isEmpty ? "Invalid command arguments." : cleaned,
                    exitCode: .usageError,
                    hint: "Run granny --help for available subcommands and flags."
                )
            )
        }
        return PermissionHostOneShotResult(error: error)
    }
}

struct ServePermissionHost: GrannyCommand {
    static let configuration = CommandConfiguration(commandName: "serve-host", shouldDisplay: false)
    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission
    @OptionGroup var options: GrannyOptions

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) async throws
        -> PermissionHostOneShotResult {
        let server = PermissionHostServer { _, _ in
            throw GrannyError(code: "unsupported_command", message: "No handler registered for this host command.",
                              exitCode: .usageError)
        }
        // A verified force-stop bypasses the socket but still drains receipts and runs disposal hooks.
        let previous = signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        termination.setEventHandler { Task { await server.stop() } }
        termination.resume()
        defer {
            termination.cancel()
            signal(SIGTERM, previous)
        }
        try server.start()
        await server.waitUntilStopped()
        return .init(exitCode: 0, stdout: Data(), stderr: Data())
    }
}

struct StopPermissionHost: GrannyCommand {
    static let configuration = CommandConfiguration(commandName: "stop-host", abstract: "Stop the Permission Host.")
    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission
    @OptionGroup var options: GrannyOptions
    @Flag(help: "Signal the verified host directly to drain and stop.") var force = false
    @Flag(help: "Quit and reopen Messages after stopping the host.") var restartMessages = false

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) async throws
        -> PermissionHostOneShotResult {
        let result = try await PermissionHostClient().stopHostAsync(force: force)
        if restartMessages { try await Self.restartPrimaryMessages() }
        return try response([result], preservingFalseFor: ["wasRunning"])
    }

    @MainActor
    private static func restartPrimaryMessages() async throws {
        let identifier = "com.apple.MobileSMS"
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
            throw GrannyError(code: "messages_missing", message: "Could not locate Messages.app.")
        }
        let primary = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .filter { $0.activationPolicy == .regular }
        for app in primary {
            guard app.terminate() || app.isTerminated else { throw POSIXError(.EBUSY) }
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while primary.contains(where: { !$0.isTerminated }) {
            guard ContinuousClock.now < deadline else {
                throw GrannyError(code: "messages_quit_timeout", message: "Messages did not finish quitting.")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.allowsRunningApplicationSubstitution = false
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }
}

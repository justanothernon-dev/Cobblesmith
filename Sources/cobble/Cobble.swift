import ArgumentParser
import CobbleCalendar
import CobbleContacts
import CobbleMessages
import CobblePhotos
import CobbleReminders
import CobbleTranscription
import Foundation
import SmithCore
import SmithIdentity
import SmithSubprocess

struct CobbleOptions: ParsableArguments {
    @Flag(
        inversion: .prefixedNo,
        help: "Run directly in-process instead of routing through the Permission Host."
    )
    var direct: Bool?

    @Flag(help: "Emit full JSON including false booleans and empty collections.")
    var full = false
}

protocol CobbleCommand: ParsableCommand {
    static var permissionRequirement: CommandPermissionRequirement { get }
    var permissionRequirement: CommandPermissionRequirement { get }
    var options: CobbleOptions { get }
    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) async throws -> PermissionHostOneShotResult
}

/// One-shot commands served by the unified warm Permission Host.
protocol WarmHostCommand: CobbleCommand {
    var executionLane: PermissionHostWireRequest.Lane { get }
    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult
}

extension WarmHostCommand {
    var executionLane: PermissionHostWireRequest.Lane { .concurrent }

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) async throws
        -> PermissionHostOneShotResult {
        try await rendered(executionMode: executionMode, environment: environment, host: nil)
    }
}

struct WarmHostServices: Sendable {
    /// Built on first use inside the Permission Host and shared by every registered domain.
    static let shared = WarmHostServices()
    let contactResolver = ContactResolver(preferTargetedEmailLookups: false)
    let calendarStore = LiveEventKitCalendarStore()
    let remindersActor = RemindersSerialActor()
}

struct WarmHostInvocation: Sendable {
    let services: WarmHostServices
    let context: PermissionHostRequestContext

    static func resolvePath(_ path: String, host: Self?) -> String {
        let cwd = host?.context.callerCwd ?? FileManager.default.currentDirectoryPath
        let absolute = SmithPaths.resolvePath(path, relativeTo: cwd)
        return URL(fileURLWithPath: absolute).standardizedFileURL.path
    }
}

/// Implemented by long-running streaming subcommands such as `cobble messages watch`.
protocol CobbleStreamingCommand: CobbleCommand {
    func runStreaming(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        emit: @escaping @Sendable (String) -> Void
    ) throws -> Int32
}

extension CobbleCommand {
    static var permissionRequirement: CommandPermissionRequirement { .requiresPermissionHost(.oneShot) }

    var permissionRequirement: CommandPermissionRequirement { Self.permissionRequirement }

    func render<Meta, Item>(
        meta: Meta, results: [Item], exitCode: SmithExitCode
    ) throws -> PermissionHostOneShotResult where Meta: Encodable & Sendable, Item: Encodable & Sendable {
        let json = try SmithJSON.encodeToString(SmithEnvelope(meta: meta, results: results), full: options.full)
        return PermissionHostOneShotResult(
            exitCode: exitCode.rawValue, stdout: Data((json + "\n").utf8), stderr: Data()
        )
    }

    func response<Item: Encodable & Sendable>(
        _ results: [Item],
        commandName: String? = nil,
        contactsAccess: ContactsAccessStatus? = nil,
        partialFailure: Bool = false
    ) throws -> PermissionHostOneShotResult {
        let meta = SmithMeta(
            command: commandName ?? Self.configuration.commandName ?? "cobble",
            version: SmithCore.version,
            commit: SmithCore.buildCommit,
            contactsAccess: contactsAccess?.rawValue,
            partialFailure: partialFailure
        )
        let envelope = SmithResponseEnvelope(meta: meta, results: results)
        let output = try SmithJSON.encodeToString(envelope, full: options.full)
        let exitCode = partialFailure ? SmithExitCode.genericFailure.rawValue : SmithExitCode.success.rawValue
        return PermissionHostOneShotResult(exitCode: exitCode, stdout: Data((output + "\n").utf8), stderr: Data())
    }
}

extension CobbleStreamingCommand {
    static var permissionRequirement: CommandPermissionRequirement { .requiresPermissionHost(.streaming) }

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) throws
        -> PermissionHostOneShotResult {
        let code = try runStreaming(executionMode: executionMode, environment: environment) { line in
            FileHandle.standardOutput.write(Data((line + "\n").utf8))
        }
        return PermissionHostOneShotResult(exitCode: code, stdout: Data(), stderr: Data())
    }
}

@main
struct Cobble: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "cobble",
        abstract: "Agent-first macOS integration CLI for Apple apps and media.",
        version: "\(SmithCore.version) (\(SmithCore.buildCommit))",
        subcommands: [
            Doctor.self,
            Authorize.self,
            Messages.self,
            Transcribe.self,
            Memos.self,
            CalendarCLI.self,
            ContactsCLI.self,
            RemindersCLI.self,
            PhotosCLI.self,
            ScopeCLI.self,
            SchemaCommand.self,
            StopPermissionHost.self,
            ServePermissionHost.self
        ]
    )

    @OptionGroup var options: CobbleOptions

    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) throws
        -> PermissionHostOneShotResult {
        try response([String]())
    }

    static func main() async {
        SubprocessRunnerRegistry.register(LiveSubprocessRunner())
        PhoneNumberMetadataProbeRegistry.register { bundle in
            SmithIdentity.canParseSamplePhoneNumber("+1 (650) 253-0000", in: bundle, allowModuleFallback: false) != nil
        }
        registerBuiltInDomains()
        let arguments = Array(CommandLine.arguments.dropFirst())
        let result = await dispatch(arguments: arguments)
        FileHandle.standardOutput.write(result.stdout)
        FileHandle.standardError.write(result.stderr)
        Foundation.exit(result.exitCode)
    }

    static func registerBuiltInDomains(in registry: DomainRegistry = .shared) {
        CobbleContactsDomain.register(in: registry)
        CobbleCalendarDomain.register(in: registry)
        CobbleRemindersDomain.register(in: registry)
        CobblePhotosDomain.register(in: registry)
        CobbleMessagesDomain.register(in: registry)
        MessagesHostWiring.registerHostHooks(in: registry)
        CobbleMemosDomain.register(in: registry)
    }

    private static func dispatch(arguments: [String]) async -> PermissionHostOneShotResult {
        do {
            var parsed = try parseAsRoot(arguments)
            guard let command = parsed as? any CobbleCommand else {
                // ArgumentParser's built-in help command throws a clean exit with the selected help text.
                try parsed.run()
                return PermissionHostOneShotResult(exitCode: 0, stdout: Data(), stderr: Data())
            }
            let environment = LiveSystemEnvironment()
            if command is Authorize || command is ScopeSetup {
                try AuthorizeService(environment: environment).requireInteractiveTTY()
            }
            return try await dispatchFromCaller(command, arguments: arguments, environment: environment)
        } catch {
            return result(for: error, full: arguments.contains("--full"))
        }
    }

    private static func dispatchFromCaller(
        _ command: any CobbleCommand, arguments: [String], environment: any SystemEnvironment
    ) async throws -> PermissionHostOneShotResult {
        try CommandScope.enforceCallerToken(command, arguments)
        let context = PermissionHostContext.current()
        let requirement = command.permissionRequirement
        let needsConfig = requirement != .zeroPermission || MessagesHostWiring.isHostedMessagesCommand(command)
        let config = needsConfig ? try SmithConfigLoader.load() : SmithConfig.default
        let isDirect = try CommandScope.shouldRunDirect(command, arguments, config: config)
        if !context.isRunningInsidePermissionHost,
           let hosted = try await MessagesHostWiring.route(command, arguments, config: config,
                                                           environment: environment) {
            return hosted
        }
        if let warm = command as? any WarmHostCommand,
           requirement != .zeroPermission,
           !isDirect,
           !context.isRunningInsidePermissionHost {
            return try await sendWarmRequest(warm, arguments: arguments, environment: environment)
        }
        try CommandScope.requireInProcessAllowed(arguments, insideHost: context.isRunningInsidePermissionHost)
        let executionMode: DoctorExecutionMode = context.isRunningInsidePermissionHost && !isDirect
            ? .permissionHost : .direct
        if let streaming = command as? any CobbleStreamingCommand {
            let exitCode = try streaming.runStreaming(executionMode: executionMode, environment: environment) { line in
                FileHandle.standardOutput.write(Data((line + "\n").utf8))
            }
            return PermissionHostOneShotResult(exitCode: exitCode, stdout: Data(), stderr: Data())
        }
        return try await command.rendered(executionMode: executionMode, environment: environment)
    }

    private static func sendWarmRequest(
        _ warm: any WarmHostCommand,
        arguments: [String], environment: any SystemEnvironment
    ) async throws -> PermissionHostOneShotResult {
        let request = PermissionHostWireRequest(
            kind: .oneShot, lane: warm.executionLane, buildCommit: SmithCore.buildCommit,
            callerCwd: FileManager.default.currentDirectoryPath, callerInteractiveTTY: environment.isInteractiveTTY,
            arguments: arguments, scopeToken: ScopeToken.fromEnvironment()
        )
        return try await PermissionHostClient().sendOneShot(request)
    }

    fileprivate static func dispatchWarm(
        command parsed: any ParsableCommand, lane: PermissionHostWireRequest.Lane, invocation: WarmHostInvocation
    ) async -> PermissionHostOneShotResult {
        do {
            guard let command = parsed as? any WarmHostCommand,
                  command.permissionRequirement != .zeroPermission, command.options.direct != true else {
                throw SmithError(code: "unsupported_command", message: "No handler registered for this host command.",
                                  exitCode: .usageError)
            }
            guard command.executionLane == lane else {
                throw SmithError(code: "write_lane_mismatch", message: "Write mode differs from the requested lane.",
                                  exitCode: .permissionOrGuardBlocked, retrySafe: true)
            }
            let environment = LiveSystemEnvironment(
                callerInteractiveTTYOverride: invocation.context.callerInteractiveTTY
            )
            return try await command.rendered(
                executionMode: .permissionHost, environment: environment, host: invocation
            )
        } catch {
            let full = (parsed as? any CobbleCommand)?.options.full ?? false
            return result(for: error, full: full)
        }
    }

    /// Help and version text go to stdout with exit 0; validation and runtime failures become a plain `{error}`
    /// JSON envelope on stdout with their mapped exit code.
    private static func result(for error: any Error, full: Bool = false) -> PermissionHostOneShotResult {
        if error is SmithError {
            return PermissionHostOneShotResult(error: error, full: full)
        }
        let parserExitCode = exitCode(for: error)
        let message = fullMessage(for: error)
        if parserExitCode == .success {
            let text = Data((message.isEmpty ? "" : message + "\n").utf8)
            return PermissionHostOneShotResult(exitCode: SmithExitCode.success.rawValue, stdout: text, stderr: Data())
        }
        if parserExitCode == .validationFailure {
            let cleaned = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return PermissionHostOneShotResult(
                error: SmithError(
                    code: "usage_error",
                    message: cleaned.isEmpty ? "Invalid command arguments." : cleaned,
                    exitCode: .usageError,
                    hint: "Run cobble --help for available subcommands and flags."
                ),
                full: full
            )
        }
        return PermissionHostOneShotResult(error: error, full: full)
    }
}

/// Builds the Permission Host from the registered domains: each contributes its warm service, request handlers,
/// lifecycle hooks and Write Lane, so no single domain owns host startup.
struct WarmHostRouter: Sendable {
    let descriptors: [DomainDescriptor]
    let services: WarmHostServices
    /// Each domain's own warm service, kept alive for the host's lifetime.
    let domainServices: [String: any Sendable]

    init(registry: DomainRegistry = .shared, services: WarmHostServices = .shared) {
        descriptors = registry.allDescriptors()
        self.services = services
        domainServices = Dictionary(uniqueKeysWithValues: descriptors.compactMap { descriptor in
            descriptor.makeWarmService.map { (descriptor.id, $0()) }
        })
    }

    func makeServer() -> PermissionHostServer {
        PermissionHostServer(
            onDispose: {
                for descriptor in descriptors { try await descriptor.hostHooks.onDispose?() }
            },
            onConfigReload: { config in
                for descriptor in descriptors { descriptor.hostHooks.onConfigReload?(config) }
            },
            scopeResolver: { CommandScope.accessRequest($0.arguments) },
            oneShotHandler: oneShot,
            streamHandler: stream
        )
    }

    private func oneShot(
        _ request: PermissionHostWireRequest, _ context: PermissionHostRequestContext
    ) async throws -> PermissionHostOneShotResult {
        if let domain = request.lane.writeDomain, !descriptors.contains(where: { $0.writeLane == domain }) {
            throw SmithError(code: "write_lane_mismatch", message: "No registered domain owns this Write Lane.",
                              exitCode: .permissionOrGuardBlocked, retrySafe: true)
        }
        for descriptor in descriptors {
            if let result = try await descriptor.hostHooks.oneShotHandler?(request, context) { return result }
        }
        return await Cobble.dispatchWarm(
            command: try Cobble.parseAsRoot(request.arguments), lane: request.lane,
            invocation: .init(services: services, context: context)
        )
    }

    private func stream(
        _ request: PermissionHostWireRequest, _ context: PermissionHostRequestContext,
        emit: @escaping @Sendable (String) -> Void
    ) async throws -> Int32 {
        for descriptor in descriptors {
            if let code = try await descriptor.hostHooks.streamHandler?(request, context, emit) { return code }
        }
        throw SmithError(code: "unsupported_stream", message: "Unknown host stream.", exitCode: .usageError)
    }

    /// Runs after a verified force-stop, when the host could not run its own disposal hooks.
    static func forceCleanup(registry: DomainRegistry = .shared) throws {
        for descriptor in registry.allDescriptors() { try descriptor.hostHooks.onForceCleanup?() }
    }
}

struct ServePermissionHost: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "serve-host", shouldDisplay: false)
    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission
    @OptionGroup var options: CobbleOptions

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) async throws
        -> PermissionHostOneShotResult {
        let server = WarmHostRouter().makeServer()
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

struct StopPermissionHost: CobbleCommand {
    static let configuration = CommandConfiguration(commandName: "stop-host", abstract: "Stop the Permission Host.")
    static let permissionRequirement: CommandPermissionRequirement = .zeroPermission
    @OptionGroup var options: CobbleOptions
    @Flag(help: "Signal the verified host directly to drain and stop.") var force = false
    @Flag(help: "Quit and reopen Messages after stopping the host.") var restartMessages = false

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) async throws
        -> PermissionHostOneShotResult {
        let result = try await PermissionHostClient().stopHostAsync(
            force: force, onForceCleanup: { try WarmHostRouter.forceCleanup() }
        )
        if restartMessages { try await LiveWriteHostRuntime.restart() }
        return try response([result])
    }
}

import ArgumentParser
import CobbleCalendar
import CobbleContacts
import CobbleMail
import CobbleMaps
import CobbleMessages
import CobbleNotes
import CobblePhone
import CobblePhotos
import CobbleReminders
import CobbleScreen
import CobbleSemanticIndex
import CobbleVoiceMemos
import Foundation
import SmithCore
import SmithIdentity
import SmithMLContract
import SmithSubprocess

@main
struct Cobble: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "cobble",
        abstract: "Agent-first macOS integration CLI for Apple apps and media.",
        version: "\(SmithCore.version) (\(SmithCore.buildCommit))",
        subcommands: [
            Doctor.self,
            Authorize.self,
            CallsCLI.self,
            VoicemailCLI.self,
            MailCLI.self,
            MapsCLI.self,
            Messages.self,
            Transcribe.self,
            Memos.self,
            Classify.self,
            Speak.self,
            SearchCLI.self,
            MLCLI.self,
            CalendarCLI.self,
            ContactsCLI.self,
            RemindersCLI.self,
            PhotosCLI.self,
            NotesCLI.self,
            ScreenCLI.self,
            ScopeCLI.self,
            SchemaCommand.self,
            StopPermissionHost.self,
            ServePermissionHost.self
        ]
    )

    @OptionGroup var options: CobbleOptions

    var route: CommandRoute { .local { _, _ in try renderPage(SmithPage(results: [String]())) } }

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
        CobbleCallsDomain.register(in: registry)
        CobbleVoicemailDomain.register(in: registry)
        VoicemailCLI.Stage.registerStreamHandler(in: registry)
        CobbleMailDomain.register(in: registry)
        CobbleMapsDomain.register(in: registry)
        CobbleNotesDomain.register(in: registry)
        CobbleScreenDomain.register(in: registry)
        CobbleCalendarDomain.register(in: registry)
        CobbleRemindersDomain.register(in: registry)
        CobblePhotosDomain.register(in: registry)
        CobbleMessagesDomain.register(in: registry)
        Watch.registerStreamHandler(in: registry)
        CobbleMemosDomain.register(in: registry)
    }

    private static func dispatch(arguments: [String]) async -> PermissionHostOneShotResult {
        do {
            var parsed = try parseAsRoot(arguments)
            guard let command = parsed as? any CobbleCommand else {
                let flags = arguments.prefix { $0 != "--" }
                if flags.contains("--direct") {
                    try CommandScope.requireInProcessAllowed(arguments, insideHost: false)
                }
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
            return result(for: error)
        }
    }

    private static func dispatchFromCaller(
        _ command: any CobbleCommand, arguments: [String], environment: any SystemEnvironment
    ) async throws -> PermissionHostOneShotResult {
        try CommandScope.authorizeCaller(command, arguments)
        let route = command.route
        let insideHost = PermissionHostContext.current().isRunningInsidePermissionHost
        let config = route.isHostServed ? try SmithConfigLoader.load() : SmithConfig.default
        let isDirect = try CommandScope.shouldRunDirect(command, arguments, config: config)
        // A domain that never runs in the caller's process reaches the host even from inside the app bundle.
        let hostOnly = CommandScope.descriptor(arguments)?.allowDirect == false
        if route.isHostServed, !isDirect, !insideHost || hostOnly {
            return try await forward(route, arguments: arguments, config: config, environment: environment)
        }
        try CommandScope.requireInProcessAllowed(arguments, insideHost: insideHost)
        let executionMode: DoctorExecutionMode = insideHost && !isDirect ? .permissionHost : .direct
        return try await route.body(executionMode, environment, nil)
    }

    /// Hands a command to the Permission Host: a stream, the route's own hand-off, or a plain forward.
    private static func forward(
        _ route: CommandRoute, arguments: [String], config: SmithConfig, environment: any SystemEnvironment
    ) async throws -> PermissionHostOneShotResult {
        let cwd = FileManager.default.currentDirectoryPath
        let interactive = environment.isInteractiveTTY
        let client = PermissionHostClient()
        func request(
            _ kind: PermissionHostWireRequest.Kind, _ arguments: [String], _ lane: PermissionHostWireRequest.Lane
        ) -> PermissionHostWireRequest {
            PermissionHostWireRequest(
                kind: kind, lane: lane, buildCommit: SmithCore.buildCommit, callerCwd: cwd,
                callerInteractiveTTY: interactive, arguments: arguments, scopeToken: ScopeToken.fromEnvironment()
            )
        }
        if route.requirement == .requiresPermissionHost(.streaming) {
            let streaming = request(.streaming, arguments, .concurrent)
            let interrupt = WatchInterrupt()
            defer { interrupt.restore() }
            return try await withThrowingTaskGroup(of: Int32.self) { group in
                group.addTask {
                    try await client.sendStreaming(streaming) {
                        FileHandle.standardOutput.write(Data(($0 + "\n").utf8))
                    }
                }
                group.addTask { await interrupt.wait(); return 0 }
                defer { group.cancelAll() }
                return try await .init(exitCode: group.next() ?? 0)
            }
        }
        let send: (_ arguments: [String], _ lane: PermissionHostWireRequest.Lane) async throws
            -> PermissionHostOneShotResult = { try await client.sendOneShot(request(.oneShot, $0, $1)) }
        let lease: (_ arguments: [String], _ body: (String) async throws -> PermissionHostOneShotResult) async throws
            -> PermissionHostOneShotResult = { args, body in
                try await client.withStreamingLease(request(.streaming, args, .concurrent), body: body)
            }
        if let handoff = route.callerHandoff {
            return try await handoff(
                CallerHandoff(arguments: arguments, config: config, callerCwd: cwd, send: send, lease: lease)
            )
        }
        return try await send(arguments, route.lane(config))
    }

    /// Runs one parsed request inside the Permission Host on the warm services it was handed.
    static func runHosted(
        _ parsed: any ParsableCommand, arguments: [String], lane: PermissionHostWireRequest.Lane,
        invocation: WarmHostInvocation
    ) async throws -> PermissionHostOneShotResult {
        let command = parsed as? any CobbleCommand
        // A command with a caller hand-off renders its own failures on the caller's side.
        let callerRendersFailures = command?.route.callerHandoff != nil
        do {
            let route = try CommandScope.hostRoute(parsed, arguments)
            guard route.lane(invocation.context.config) == lane else {
                throw SmithError(code: "write_lane_mismatch", message: "Write mode differs from the requested lane.",
                                  exitCode: .permissionOrGuardBlocked, retrySafe: true)
            }
            let environment = LiveSystemEnvironment(
                callerInteractiveTTYOverride: invocation.context.callerInteractiveTTY
            )
            return try await route.body(.permissionHost, environment, invocation)
        } catch where !callerRendersFailures {
            return result(for: error)
        }
    }

    private static func result(for error: any Error) -> PermissionHostOneShotResult {
        renderedFailure(error, usageHint: "Run cobble --help for available subcommands and flags.")
    }
}

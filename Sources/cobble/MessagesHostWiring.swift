import ArgumentParser
import Foundation
import SmithCore
import SmithIdentity
import CobbleMessages

protocol HostedMessagesReadCommand: CobbleCommand {
    func read(using host: MessagesHostWiring) async throws -> PermissionHostOneShotResult
}

extension HostedMessagesReadCommand {
    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) async throws
        -> PermissionHostOneShotResult {
        try await read(using: MessagesHostWiring())
    }
}

protocol HostedMessagesWriteCommand: CobbleCommand, ScopeLevelDeclaring {
    var flags: MessagesWriteFlags { get }
    func action(callerCwd: String) throws -> WriteAction
}

extension HostedMessagesWriteCommand {
    static var permissionRequirement: CommandPermissionRequirement { .zeroPermission }
    var scopeLevel: String { "rw" }

    func invocation(config: SmithConfig, cwd: String) throws -> WriteInvocation {
        try WriteInvocation(action(callerCwd: cwd), flags: flags, config: config, full: options.full)
    }

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) async throws
        -> PermissionHostOneShotResult {
        let write: WriteInvocation
        do {
            write = try invocation(config: SmithConfigLoader.load(), cwd: FileManager.default.currentDirectoryPath)
        } catch {
            return WriteInvocation.errorResult(for: error)
        }
        let runtime = LiveWriteHostRuntime(paths: .directProcessDefault())
        let wiring = MessagesHostWiring(runtime: runtime)
        let result: PermissionHostOneShotResult
        do {
            result = try await wiring.execute(write)
        } catch {
            result = WriteInvocation.errorResult(for: error)
        }
        guard let warning = await wiring.coordinator.finalizeDirectWrite(
            dryRun: write.dryRun,
            remainingSecondaryPIDs: { runtime.remainingSecondaryPIDs() },
            shutdownEngine: { await LiveBeeperMessagesEngine.shutdown() }
        ) else {
            return result
        }
        return PermissionHostOneShotResult(
            exitCode: result.exitCode, stdout: result.stdout, stderr: result.stderr + Data(warning.utf8)
        )
    }
}

struct MessagesHostWiring: Sendable {
    let coordinator: MessagesHostCoordinator
    let extendedReads: MessagesExtendedReadService
    let watchService: MessagesWatchService

    init(
        contactResolver: ContactResolver = ContactResolver(),
        runtime: LiveWriteHostRuntime = LiveWriteHostRuntime()
    ) {
        let store = SQLiteChatStore()
        let reads = LiveBeeperMessagesEngine(chatStore: store)
        let writes = LiveBeeperMessagesWriteEngine(chatStore: store, runtime: runtime)
        let watch = MessagesWatchBroadcaster(upstream: LiveBeeperMessagesWatchEngine(chatStore: store))
        coordinator = MessagesHostCoordinator(
            readEngine: reads, writeEngine: writes, advancedWriteEngine: writes,
            watchBroadcaster: watch, contactResolver: contactResolver, runtime: runtime,
            secondaryController: LiveMessagesSecondaryController(engine: writes)
        )
        extendedReads = MessagesExtendedReadService(engine: LiveBeeperMessagesEngine(chatStore: store,
                                                                                    extendedHistory: true),
                                                   indexStore: store, contactResolver: contactResolver)
        watchService = MessagesWatchService(watchEngine: watch, watchStore: store, readEngine: reads,
                                           contactResolver: contactResolver)
    }

    func execute(_ write: WriteInvocation) async throws -> PermissionHostOneShotResult {
        try await coordinator.performWrite(primaryInstance: write.primary, dryRun: write.dryRun) { service, advanced in
            try await write.execute(service, advanced: advanced)
        }
    }

    static func cleanSecondaries() throws {
        try LiveWriteHostRuntime().cleanOwnershipJournal()
    }

    /// The host's one Messages wiring, built on first use so plain CLI runs never construct it.
    private static let hosted = MessagesHostWiring(contactResolver: WarmHostServices.shared.contactResolver)

    /// Messages joins neutral Permission Host startup as one registered domain among the others.
    static var hostHooks: DomainHostHooks {
        DomainHostHooks(
            oneShotHandler: { request, context in
                try await hosted.handle(Cobble.parseAsRoot(request.arguments), lane: request.lane, context: context)
            },
            streamHandler: { request, context, emit in
                guard try Cobble.parseAsRoot(request.arguments) is Watch else { return nil }
                return try await hosted.stream(request, context, emit: emit)
            },
            onDispose: {
                try await hosted.coordinator.shutdown()
                await LiveBeeperMessagesEngine.shutdown()
            },
            onConfigReload: { hosted.coordinator.configDidReload($0) },
            onForceCleanup: cleanSecondaries
        )
    }

    static func registerHostHooks(in registry: DomainRegistry = .shared) {
        guard let descriptor = registry.descriptor(for: CobbleMessagesDomain.descriptor.id) else { return }
        registry.register(descriptor.withHostHooks(hostHooks))
    }

    private func handle(
        _ command: any ParsableCommand, lane: PermissionHostWireRequest.Lane, context: PermissionHostRequestContext
    ) async throws -> PermissionHostOneShotResult? {
        if let read = command as? any HostedMessagesReadCommand, lane == .concurrent {
            return try await read.read(using: self)
        }
        if let command = command as? any HostedMessagesWriteCommand {
            let write = try command.invocation(config: context.config, cwd: context.callerCwd)
            guard write.lane == lane else {
                throw SmithError(code: "write_lane_mismatch", message: "Write mode differs from the requested lane.",
                                  exitCode: .permissionOrGuardBlocked, retrySafe: true)
            }
            return try await execute(write)
        }
        return nil
    }

    private func stream(_ request: PermissionHostWireRequest, _: PermissionHostRequestContext,
                        emit: @escaping @Sendable (String) -> Void) async throws -> Int32 {
        guard let watch = try Cobble.parseAsRoot(request.arguments) as? Watch else {
            throw SmithError(code: "unsupported_stream", message: "Unknown host stream.", exitCode: .usageError)
        }
        return try await watchService.run(watch.watchOptions(), emit: emit) {
            // The server cancels the handler on peer EOF or host shutdown.
            let signal = AsyncStream<Void> { _ in }
            for await _ in signal {}
        }.rawValue
    }

    static func isHostedMessagesCommand(_ command: any CobbleCommand) -> Bool {
        command is any HostedMessagesWriteCommand
            || command is Watch
            || command is any HostedMessagesReadCommand
    }

    static func route(
        _ command: any CobbleCommand,
        _ arguments: [String],
        config: SmithConfig,
        environment: any SystemEnvironment
    ) async throws -> PermissionHostOneShotResult? {
        let writer = command as? any HostedMessagesWriteCommand
        let streaming = command is Watch
        guard writer != nil || streaming || command is any HostedMessagesReadCommand else { return nil }
        guard try !CommandScope.shouldRunDirect(command, arguments, config: config) else { return nil }
        let cwd = FileManager.default.currentDirectoryPath
        let write: WriteInvocation?
        do {
            write = try writer?.invocation(config: config, cwd: cwd)
        } catch {
            return WriteInvocation.errorResult(for: error)
        }
        // The long-lived host does not inherit environment overrides from subsequent callers.
        var forwarded = arguments
        if write?.primary == true && writer?.flags.primaryInstance == false {
            forwarded.insert("--primary-instance", at: forwarded.firstIndex(of: "--") ?? forwarded.endIndex)
        }
        let request = PermissionHostWireRequest(
            kind: streaming ? .streaming : .oneShot, lane: write?.lane ?? .concurrent,
            buildCommit: SmithCore.buildCommit, callerCwd: cwd,
            callerInteractiveTTY: environment.isInteractiveTTY, arguments: forwarded,
            scopeToken: ScopeToken.fromEnvironment()
        )
        let client = PermissionHostClient()
        if streaming {
            let interrupt = WatchInterrupt()
            defer { interrupt.restore() }
            return try await withThrowingTaskGroup(of: Int32.self) { group in
                group.addTask {
                    try await client.sendStreaming(request) { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) }
                }
                group.addTask { await interrupt.wait(); return 0 }
                defer { group.cancelAll() }
                return try await .init(exitCode: group.next() ?? 0)
            }
        }
        do {
            return try await client.sendOneShot(request)
        } catch let error as SmithError where error.code == "uncertain_write" {
            guard let write, !write.dryRun else { throw error }
            return try write.postDispatchDisconnectResult(error.message)
        } catch let error as POSIXError where error.code == .EPROTO && request.lane.isSerializedWrite {
            guard let write else { throw error }
            return try write.postDispatchDisconnectResult("Invalid Permission Host receipt")
        } catch where write != nil {
            return WriteInvocation.errorResult(for: error)
        }
    }
}

private extension WriteInvocation {
    var lane: PermissionHostWireRequest.Lane { dryRun ? .concurrent : .writeLane(of: CobbleMessagesDomain.descriptor) }
}

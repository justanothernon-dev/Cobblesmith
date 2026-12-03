import ArgumentParser
import Foundation
import GrannyCore
import GrannyMessages

protocol HostedMessagesReadCommand: GrannyCommand {
    func read(using host: MessagesHostWiring) async throws -> PermissionHostOneShotResult
}

extension HostedMessagesReadCommand {
    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) async throws
        -> PermissionHostOneShotResult {
        try await read(using: MessagesHostWiring())
    }
}

protocol HostedMessagesWriteCommand: GrannyCommand {
    var flags: MessagesWriteFlags { get }
    func action(callerCwd: String) throws -> WriteAction
}

extension HostedMessagesWriteCommand {
    static var permissionRequirement: CommandPermissionRequirement { .zeroPermission }

    func invocation(config: GrannyConfig, cwd: String) throws -> WriteInvocation {
        try WriteInvocation(action(callerCwd: cwd), flags: flags, config: config)
    }

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) async throws
        -> PermissionHostOneShotResult {
        do {
            let write = try invocation(config: GrannyConfigLoader.load(), cwd: FileManager.default.currentDirectoryPath)
            let runtime = LiveWriteHostRuntime(paths: .directProcessDefault())
            let wiring = MessagesHostWiring(runtime: runtime)
            let result: PermissionHostOneShotResult
            do {
                result = try await wiring.execute(write)
            } catch {
                result = WriteInvocation.errorResult(for: error)
            }
            if let warning = await wiring.coordinator.finalizeDirectWrite(
                dryRun: write.dryRun,
                remainingSecondaryPIDs: { runtime.remainingSecondaryPIDs() },
                shutdownEngine: { await LiveBeeperMessagesEngine.shutdown() }
            ) {
                var stderr = result.stderr
                stderr.append(Data(warning.utf8))
                return PermissionHostOneShotResult(exitCode: result.exitCode, stdout: result.stdout, stderr: stderr)
            }
            return result
        } catch {
            return WriteInvocation.errorResult(for: error)
        }
    }
}

struct MessagesHostWiring: Sendable {
    let coordinator: MessagesHostCoordinator
    let extendedReads: MessagesExtendedReadService
    let watchService: MessagesWatchService
    private let runtime: LiveWriteHostRuntime

    init(
        contactResolver: ContactResolver = ContactResolver(),
        runtime: LiveWriteHostRuntime = LiveWriteHostRuntime()
    ) {
        self.runtime = runtime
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

    typealias OtherCommandHandler = @Sendable (
        any ParsableCommand, PermissionHostWireRequest.Lane, PermissionHostRequestContext
    ) async -> PermissionHostOneShotResult

    func makeServer(otherCommands: @escaping OtherCommandHandler = { _, _, _ in
        PermissionHostOneShotResult(error: GrannyError(
            code: "unsupported_command", message: "Unknown host command.", exitCode: .usageError
        ))
    }) -> PermissionHostServer {
        PermissionHostServer(onStart: {
            do {
                try runtime.cleanOwnershipJournal()
            } catch {
                FileHandle.standardError.write(
                    Data("granny: unable to reclaim orphaned hidden Messages on host start: \(error)\n".utf8)
                )
            }
        }, onDispose: {
            try await coordinator.shutdown()
            await LiveBeeperMessagesEngine.shutdown()
        }, onConfigReload: coordinator.configDidReload, oneShotHandler: { request, context in
            let command = try Granny.parseAsRoot(request.arguments)
            if let result = try await handle(command, lane: request.lane, context: context) { return result }
            return await otherCommands(command, request.lane, context)
        }, streamHandler: stream)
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
                throw GrannyError(code: "write_lane_mismatch", message: "Write mode differs from the requested lane.",
                                  exitCode: .permissionOrGuardBlocked, retrySafe: true)
            }
            return try await execute(write)
        }
        return nil
    }

    private func stream(_ request: PermissionHostWireRequest, _: PermissionHostRequestContext,
                        emit: @escaping @Sendable (String) -> Void) async throws -> Int32 {
        guard let watch = try Granny.parseAsRoot(request.arguments) as? Watch else {
            throw GrannyError(code: "unsupported_stream", message: "Unknown host stream.", exitCode: .usageError)
        }
        return try await watchService.run(watch.watchOptions(), emit: emit) {
            // The server cancels the handler on peer EOF or host shutdown.
            let signal = AsyncStream<Void> { _ in }
            for await _ in signal {}
        }.rawValue
    }

    static func isHostedMessagesCommand(_ command: any GrannyCommand) -> Bool {
        command is any HostedMessagesWriteCommand
            || command is Watch
            || command is any HostedMessagesReadCommand
    }

    static func route(
        _ command: any GrannyCommand,
        _ arguments: [String],
        config: GrannyConfig,
        environment: any SystemEnvironment
    ) async throws -> PermissionHostOneShotResult? {
        let writer = command as? any HostedMessagesWriteCommand
        let streaming = command is Watch
        guard writer != nil || streaming || command is any HostedMessagesReadCommand else { return nil }
        guard !(command.options.direct ?? config.direct) else { return nil }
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
            buildCommit: GrannyCore.buildCommit, callerCwd: cwd,
            callerInteractiveTTY: environment.isInteractiveTTY, arguments: forwarded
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
        } catch let error as GrannyError where error.code == "uncertain_write" {
            guard let write, !write.dryRun else { throw error }
            return try write.postDispatchDisconnectResult(error.message)
        } catch let error as POSIXError where error.code == .EPROTO && request.lane == .serializedWrite {
            guard let write else { throw error }
            return try write.postDispatchDisconnectResult("Invalid Permission Host receipt")
        } catch where write != nil {
            return WriteInvocation.errorResult(for: error)
        }
    }
}

private extension WriteInvocation {
    var lane: PermissionHostWireRequest.Lane { dryRun ? .concurrent : .serializedWrite }
}

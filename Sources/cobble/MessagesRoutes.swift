import ArgumentParser
import CobbleMessages
import Foundation
import SmithCore

extension Messages {
    /// The Permission Host's warm Messages service, or a fresh one for an in-process run.
    static func service(_ host: WarmHostInvocation?) -> MessagesWarmService {
        host?.service(of: CobbleMessagesDomain.descriptor) ?? MessagesWarmService()
    }
}

extension CommandRoute {
    /// `unread`, `recent` and `owe`: passive Conversation reads.
    static func messagesRead(
        _ command: some CobbleCommand, _ verb: MessagesReadVerb, _ options: MessagesReadOptions
    ) -> CommandRoute {
        .host { _, _, host in
            let output = try await Messages.service(host).coordinator.performRead {
                try await verb.read($0, options: options)
            }
            let meta = SmithMeta(
                command: "messages \(verb.rawValue)",
                version: SmithCore.version,
                commit: SmithCore.buildCommit,
                contactsAccess: output.meta.contactsAccess,
                partial: output.meta.partial,
                warnings: output.meta.warnings,
                nextCursor: output.meta.nextCursor,
                automatedHidden: output.meta.automatedHidden
            )
            return try command.messagesEnvelope(meta, output.results, exitCode: output.exitCode)
        }
    }

    /// `thread`, `search` and `who`: reads over extended history and the search index.
    static func messagesExtendedRead<Item: Codable & Sendable & Equatable>(
        _ command: some CobbleCommand,
        _ read: @escaping @Sendable (MessagesExtendedReadService) async throws -> MessagesReadOutput<Item>
    ) -> CommandRoute {
        .host { _, _, host in
            let output = try await read(Messages.service(host).extendedReads)
            let meta = SmithMeta(
                command: output.meta.command, version: SmithCore.version, commit: SmithCore.buildCommit,
                contactsAccess: output.meta.contactsAccess, partial: output.meta.partial,
                partialFailure: output.meta.partialFailure, warnings: output.meta.warnings,
                nextCursor: output.meta.nextCursor, query: output.meta.query
            )
            return try command.messagesEnvelope(meta, output.results, exitCode: output.exitCode)
        }
    }

    /// A Messages write. It stays zero-permission so targets and flags are validated in the caller's process
    /// before anything touches the Permission Host; the hand-off then forwards it and recovers a lost receipt.
    static func messagesWrite(
        _ command: some CobbleCommand, _ flags: MessagesWriteFlags,
        _ action: @escaping (_ callerCwd: String) throws -> WriteAction
    ) -> CommandRoute {
        let full = command.options.full
        let invocation: (SmithConfig, String) throws -> WriteInvocation = { config, cwd in
            try WriteInvocation(action(cwd), flags: flags, config: config, full: full)
        }
        return CommandRoute(
            requirement: .zeroPermission,
            scopeLevel: "rw",
            lane: { WriteInvocation.lane(dryRun: flags.dryRun ?? $0.messages.defaultDryRun) },
            callerHandoff: { call in
                let write: WriteInvocation
                do {
                    write = try invocation(call.config, call.callerCwd)
                } catch {
                    return WriteInvocation.errorResult(for: error)
                }
                return try await write.forward(call, explicitPrimary: flags.primaryInstance)
            },
            body: { _, _, host in
                if let host {
                    let write = try invocation(host.context.config, host.context.callerCwd)
                    return try await write.perform(on: Messages.service(host))
                }
                return await WriteInvocation.runDirect { try invocation(SmithConfigLoader.load(), $0) }
            }
        )
    }
}

private extension CobbleCommand {
    func messagesEnvelope<Item: Encodable & Sendable>(
        _ meta: SmithMeta, _ results: [Item], exitCode: SmithExitCode
    ) throws -> PermissionHostOneShotResult {
        let envelope = SmithResponseEnvelope(meta: meta, results: results)
        let text = try SmithJSON.encodeToString(envelope, full: options.full)
        return PermissionHostOneShotResult(
            exitCode: exitCode.rawValue, stdout: Data((text + "\n").utf8), stderr: Data()
        )
    }
}

extension WriteInvocation {
    static func lane(dryRun: Bool) -> PermissionHostWireRequest.Lane {
        dryRun ? .concurrent : .writeLane(of: CobbleMessagesDomain.descriptor)
    }

    func perform(on service: MessagesWarmService) async throws -> PermissionHostOneShotResult {
        try await service.coordinator.performWrite(primaryInstance: primary, dryRun: dryRun) { writes, advanced in
            try await execute(writes, advanced: advanced)
        }
    }

    /// Forwards a locally validated write and turns a lost or malformed receipt into an Uncertain Write.
    func forward(_ call: CallerHandoff, explicitPrimary: Bool) async throws -> PermissionHostOneShotResult {
        // The long-lived host does not inherit environment overrides from subsequent callers.
        var forwarded = call.arguments
        if primary && !explicitPrimary {
            forwarded.insert("--primary-instance", at: forwarded.firstIndex(of: "--") ?? forwarded.endIndex)
        }
        let lane = Self.lane(dryRun: dryRun)
        do {
            return try await call.send(forwarded, lane)
        } catch let error as SmithError where error.code == "uncertain_write" {
            guard !dryRun else { throw error }
            return try postDispatchDisconnectResult(error.message)
        } catch let error as POSIXError where error.code == .EPROTO && lane.isSerializedWrite {
            return try postDispatchDisconnectResult("Invalid Permission Host receipt")
        } catch {
            return Self.errorResult(for: error)
        }
    }

    /// A `--direct` write in the caller's own process: its own hidden-instance runtime, then cleanup of any
    /// secondary instance it started, with a stderr warning when that cleanup fails.
    static func runDirect(
        _ invocation: (_ callerCwd: String) throws -> WriteInvocation
    ) async -> PermissionHostOneShotResult {
        let write: WriteInvocation
        do {
            write = try invocation(FileManager.default.currentDirectoryPath)
        } catch {
            return errorResult(for: error)
        }
        let runtime = LiveWriteHostRuntime(paths: .directProcessDefault())
        let service = MessagesWarmService(runtime: runtime)
        let result: PermissionHostOneShotResult
        do {
            result = try await write.perform(on: service)
        } catch {
            result = errorResult(for: error)
        }
        guard let warning = await service.coordinator.finalizeDirectWrite(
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

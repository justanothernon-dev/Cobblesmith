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
    static func messagesRead<Item: Encodable & Sendable>(
        _ command: some CobbleCommand,
        _ read: @escaping @Sendable (MessagesReadService) async throws -> SmithPage<MessagesOutcomeExtras, Item>
    ) -> CommandRoute {
        .host(domain: CobbleMessagesDomain.descriptor) { _, _, host in
            let page = try await Messages.service(host).coordinator.performRead(read)
            return try command.renderPage(page)
        }
    }

    /// A Messages write. It stays zero-permission so targets and flags are validated in the caller's process
    /// before anything touches the Permission Host; the hand-off then forwards it and recovers a lost receipt.
    /// Messages runs only inside the host, so the body never runs in the caller's own process.
    static func messagesWrite(
        _ command: some CobbleCommand, markRead: Bool?,
        _ action: @escaping (_ callerCwd: String) throws -> WriteAction
    ) -> CommandRoute {
        func invocation(_ config: SmithConfig, _ cwd: String) throws -> WriteInvocation {
            WriteInvocation(try action(cwd), markRead: markRead, config: config)
        }
        return CommandRoute(
            domain: CobbleMessagesDomain.descriptor,
            requirement: .zeroPermission,
            lane: { _ in WriteInvocation.lane },
            callerHandoff: { call in
                let write: WriteInvocation
                do {
                    write = try invocation(call.config, call.callerCwd)
                } catch {
                    return WriteInvocation.errorResult(for: error)
                }
                return try await write.forward(call)
            },
            preflight: { _ = try action(FileManager.default.currentDirectoryPath) },
            body: { _, _, host in
                guard let host else { throw SmithError.directNotAllowed(domainId: CobbleMessagesDomain.descriptor.id) }
                let write = try invocation(host.context.config, host.context.callerCwd)
                return try await write.perform(on: Messages.service(host))
            }
        )
    }
}

extension WriteInvocation {
    static var lane: PermissionHostWireRequest.Lane { .writeLane(of: CobbleMessagesDomain.descriptor) }

    func perform(on service: MessagesWarmService) async throws -> PermissionHostOneShotResult {
        try await service.coordinator.performWrite { try await execute($0) }
    }

    /// Forwards a locally validated write and turns a lost or malformed receipt into an Uncertain Write.
    func forward(_ call: CallerHandoff) async throws -> PermissionHostOneShotResult {
        let lane = Self.lane
        do {
            return try await call.send(call.arguments, lane)
        } catch let error as SmithError where error.code == "uncertain_write" {
            return try postDispatchDisconnectResult(error.message)
        } catch let error as SmithError
                    where error.code == "permission_host_frame_too_large" && error.exitCode != .usageError {
            // The request reached the host; only its reply was too large, so the write may have happened.
            return try postDispatchDisconnectResult(error.message)
        } catch let error as POSIXError where error.code == .EPROTO && lane.isSerializedWrite {
            return try postDispatchDisconnectResult("Invalid Permission Host receipt")
        } catch {
            return Self.errorResult(for: error)
        }
    }
}

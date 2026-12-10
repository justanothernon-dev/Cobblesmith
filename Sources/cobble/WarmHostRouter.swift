import ArgumentParser
import CobbleMessages
import Foundation
import SmithCore
import SmithIdentity

/// Builds the Permission Host from the registered domains: each contributes its warm service, lifecycle
/// hooks, streams and Write Lane, so no single domain owns host startup.
struct WarmHostRouter: Sendable {
    let descriptors: [DomainDescriptor]
    /// One contact cache for the host's lifetime, shared by every domain that resolves identities.
    let contactResolver: ContactResolver
    /// Each domain's own warm service, kept alive for the host's lifetime.
    let domainServices: [String: any Sendable]

    init(
        registry: DomainRegistry = .shared,
        contactResolver: ContactResolver = ContactResolver(
            defaultRegion: ContactResolver.defaultRegionCode(), preferTargetedEmailLookups: false
        )
    ) {
        descriptors = registry.allDescriptors()
        self.contactResolver = contactResolver
        let context = WarmHostServiceContext(sharedServices: [contactResolver])
        domainServices = Dictionary(uniqueKeysWithValues: descriptors.compactMap { descriptor in
            descriptor.makeWarmService.map { (descriptor.id, $0(context)) }
        })
    }

    func makeServer() -> PermissionHostServer {
        PermissionHostServer(
            onDispose: {
                for descriptor in descriptors {
                    try await descriptor.hostHooks.onDispose?(domainServices[descriptor.id])
                }
            },
            onConfigReload: { config in
                for descriptor in descriptors {
                    descriptor.hostHooks.onConfigReload?(config, domainServices[descriptor.id])
                }
            },
            hasActiveBackgroundWork: {
                descriptors.contains { $0.hostHooks.hasActiveBackgroundWork?(domainServices[$0.id]) == true }
            },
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
        // The one parse of this request's arguments; the parsed command carries its own route.
        let parsed = try Cobble.parseAsRoot(request.arguments)
        return try await Cobble.runHosted(
            parsed, arguments: request.arguments, lane: request.lane,
            invocation: .init(context: context, contactResolver: contactResolver, domainServices: domainServices)
        )
    }

    private func stream(
        _ request: PermissionHostWireRequest, _ context: PermissionHostRequestContext,
        emit: @escaping @Sendable (String) -> Void
    ) async throws -> Int32 {
        for descriptor in descriptors {
            let warm = domainServices[descriptor.id]
            if let code = try await descriptor.hostHooks.streamHandler?(request, context, warm, emit) { return code }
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
    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .local(rendered) }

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
    @OptionGroup var options: CobbleOptions
    @Flag(help: "Signal the verified host directly to drain and stop.") var force = false
    @Flag(help: "Quit and reopen Messages after stopping the host.") var restartMessages = false
    var route: CommandRoute { .local(rendered) }

    func rendered(executionMode: DoctorExecutionMode, environment: any SystemEnvironment) async throws
        -> PermissionHostOneShotResult {
        let result = try await PermissionHostClient().stopHostAsync(
            force: force, onForceCleanup: { try WarmHostRouter.forceCleanup() }
        )
        if restartMessages { try await MessagesHostCoordinator.restartPrimaryMessages() }
        return try renderSingleton(result)
    }
}

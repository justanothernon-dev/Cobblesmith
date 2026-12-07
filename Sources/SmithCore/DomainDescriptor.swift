import Foundation
import Synchronization

/// Passive permission probe result contributed by a registered Apple domain.
public struct DomainPermissionProbe: Sendable, Equatable {
    public let key: String
    public let status: String
    public let isHealthy: Bool
    public let doctorRemediations: [String]
    public let manualAuthorizeSteps: [String]

    public init(
        key: String,
        status: String,
        isHealthy: Bool = true,
        doctorRemediations: [String] = [],
        manualAuthorizeSteps: [String] = []
    ) {
        self.key = key
        self.status = status
        self.isHealthy = isHealthy
        self.doctorRemediations = doctorRemediations
        self.manualAuthorizeSteps = manualAuthorizeSteps
    }
}

/// Interactive authorization prompt outcome contributed by a registered Apple domain.
public struct DomainAuthorizeOutcome: Sendable, Equatable {
    public let promptedKey: String
    public let wasPrompted: Bool

    public init(promptedKey: String, wasPrompted: Bool) {
        self.promptedKey = promptedKey
        self.wasPrompted = wasPrompted
    }
}

/// Passive runtime diagnostic payload contributed by a registered Apple domain to `cobble doctor`.
public struct DomainDoctorDiagnostic: Sendable, Equatable {
    public let key: String
    public let payload: Data?
    public let remediations: [String]

    public init(
        key: String,
        payload: Data? = nil,
        remediations: [String] = []
    ) {
        self.key = key
        self.payload = payload
        self.remediations = remediations
    }
}

/// What the Permission Host hands a domain when it builds that domain's warm service: the host-level
/// services every domain shares, looked up by type so `SmithCore` needs none of their modules.
public struct WarmHostServiceContext: Sendable {
    private let services: [ObjectIdentifier: any Sendable]

    public init(sharedServices: [any Sendable] = []) {
        var services: [ObjectIdentifier: any Sendable] = [:]
        for service in sharedServices { services[ObjectIdentifier(type(of: service))] = service }
        self.services = services
    }

    public func shared<T>(_ type: T.Type = T.self) -> T? {
        services[ObjectIdentifier(type)] as? T
    }
}

/// Permission Host hooks for what differs per domain beyond one-shot commands: streams and host lifecycle.
/// Hooks that run inside the host receive the domain's own warm service.
public struct DomainHostHooks: Sendable {
    /// Returns `nil` when the stream belongs to another domain.
    public typealias StreamHandler = @Sendable (
        PermissionHostWireRequest, PermissionHostRequestContext, _ warmService: (any Sendable)?,
        _ emit: @escaping @Sendable (String) -> Void
    ) async throws -> Int32?

    public var streamHandler: StreamHandler?
    public var onDispose: (@Sendable (_ warmService: (any Sendable)?) async throws -> Void)?
    public var onConfigReload: (@Sendable (SmithConfig, _ warmService: (any Sendable)?) -> Void)?
    /// Runs in the caller after a verified force-stop, when the host could not dispose itself.
    public var onForceCleanup: (@Sendable () throws -> Void)?
    /// A cached, nonblocking indication that a warm service is still doing work with no request in flight.
    public var hasActiveBackgroundWork: (@Sendable (_ warmService: (any Sendable)?) -> Bool)?

    public init(
        streamHandler: StreamHandler? = nil,
        onDispose: (@Sendable (_ warmService: (any Sendable)?) async throws -> Void)? = nil,
        onConfigReload: (@Sendable (SmithConfig, _ warmService: (any Sendable)?) -> Void)? = nil,
        onForceCleanup: (@Sendable () throws -> Void)? = nil,
        hasActiveBackgroundWork: (@Sendable (_ warmService: (any Sendable)?) -> Bool)? = nil
    ) {
        self.streamHandler = streamHandler
        self.onDispose = onDispose
        self.onConfigReload = onConfigReload
        self.onForceCleanup = onForceCleanup
        self.hasActiveBackgroundWork = hasActiveBackgroundWork
    }
}

/// Self-registration descriptor declared by each Apple domain module.
public struct DomainDescriptor: Sendable {
    public let id: String
    public let writeLane: String?
    public let writeLaneWaitMilliseconds: Int?
    public let capabilityLevels: [String]
    public let requiresScopedAccounts: Bool
    public let allowDirect: Bool
    public let inspectPermissions: @Sendable (DoctorExecutionMode, any SystemEnvironment) -> [DomainPermissionProbe]
    public let authorizePermissions: (@Sendable (DoctorExecutionMode, any SystemEnvironment) throws
        -> [DomainAuthorizeOutcome])?
    public let validateConfig: (@Sendable (Data, URL) throws -> Void)?
    /// Reads an idle timeout this domain's config section still carries; the host honours it when the
    /// top-level `hostIdleTimeout` is unset.
    public let hostIdleTimeout: (@Sendable (Data) -> String?)?
    /// Builds the one warm service this domain keeps alive inside the Permission Host.
    public let makeWarmService: (@Sendable (WarmHostServiceContext) -> any Sendable)?
    public let inspectDiagnostics: (
        @Sendable (DoctorExecutionMode, any SystemEnvironment, OutputView) -> [DomainDoctorDiagnostic]
    )?
    public var hostHooks: DomainHostHooks

    public init(
        id: String,
        writeLane: String? = nil,
        writeLaneWaitMilliseconds: Int? = nil,
        capabilityLevels: [String] = ["r", "rw"],
        allowDirect: Bool = true,
        requiresScopedAccounts: Bool = false,
        inspectPermissions: @escaping @Sendable (
            DoctorExecutionMode, any SystemEnvironment
        ) -> [DomainPermissionProbe] = { _, _ in [] },
        authorizePermissions: (@Sendable (
            DoctorExecutionMode, any SystemEnvironment
        ) throws -> [DomainAuthorizeOutcome])? = nil,
        validateConfig: (@Sendable (Data, URL) throws -> Void)? = nil,
        hostIdleTimeout: (@Sendable (Data) -> String?)? = nil,
        makeWarmService: (@Sendable (WarmHostServiceContext) -> any Sendable)? = nil,
        inspectDiagnostics: (@Sendable (
            DoctorExecutionMode, any SystemEnvironment
        ) -> [DomainDoctorDiagnostic])? = nil,
        hostHooks: DomainHostHooks = DomainHostHooks()
    ) {
        let wrappedDiagnostics: (
            @Sendable (DoctorExecutionMode, any SystemEnvironment, OutputView) -> [DomainDoctorDiagnostic]
        )?
        if let inspectDiagnostics {
            wrappedDiagnostics = { mode, env, _ in inspectDiagnostics(mode, env) }
        } else {
            wrappedDiagnostics = nil
        }
        self.id = id
        self.writeLane = writeLane
        self.writeLaneWaitMilliseconds = writeLaneWaitMilliseconds
        self.capabilityLevels = capabilityLevels
        self.requiresScopedAccounts = requiresScopedAccounts
        self.allowDirect = allowDirect
        self.inspectPermissions = inspectPermissions
        self.authorizePermissions = authorizePermissions
        self.validateConfig = validateConfig
        self.hostIdleTimeout = hostIdleTimeout
        self.makeWarmService = makeWarmService
        self.inspectDiagnostics = wrappedDiagnostics
        self.hostHooks = hostHooks
    }

    public init(
        id: String,
        writeLane: String? = nil,
        writeLaneWaitMilliseconds: Int? = nil,
        capabilityLevels: [String] = ["r", "rw"],
        allowDirect: Bool = true,
        requiresScopedAccounts: Bool = false,
        inspectPermissions: @escaping @Sendable (
            DoctorExecutionMode, any SystemEnvironment
        ) -> [DomainPermissionProbe] = { _, _ in [] },
        authorizePermissions: (@Sendable (
            DoctorExecutionMode, any SystemEnvironment
        ) throws -> [DomainAuthorizeOutcome])? = nil,
        validateConfig: (@Sendable (Data, URL) throws -> Void)? = nil,
        hostIdleTimeout: (@Sendable (Data) -> String?)? = nil,
        makeWarmService: (@Sendable (WarmHostServiceContext) -> any Sendable)? = nil,
        inspectDiagnosticsWithView: (@Sendable (
            DoctorExecutionMode, any SystemEnvironment, OutputView
        ) -> [DomainDoctorDiagnostic])?,
        hostHooks: DomainHostHooks = DomainHostHooks()
    ) {
        self.id = id
        self.writeLane = writeLane
        self.writeLaneWaitMilliseconds = writeLaneWaitMilliseconds
        self.capabilityLevels = capabilityLevels
        self.requiresScopedAccounts = requiresScopedAccounts
        self.allowDirect = allowDirect
        self.inspectPermissions = inspectPermissions
        self.authorizePermissions = authorizePermissions
        self.validateConfig = validateConfig
        self.hostIdleTimeout = hostIdleTimeout
        self.makeWarmService = makeWarmService
        self.inspectDiagnostics = inspectDiagnosticsWithView
        self.hostHooks = hostHooks
    }
}

public extension DomainDescriptor {
    func withHostHooks(_ hooks: DomainHostHooks) -> Self {
        var copy = self
        copy.hostHooks = hooks
        return copy
    }
}

/// Thread-safe registry of self-describing Apple domain modules.
public final class DomainRegistry: Sendable {
    public static let shared = DomainRegistry()

    private let entries: Mutex<[String: DomainDescriptor]>

    public init(descriptors: [DomainDescriptor] = []) {
        var initial: [String: DomainDescriptor] = [:]
        for descriptor in descriptors {
            initial[descriptor.id] = descriptor
        }
        self.entries = Mutex(initial)
    }

    public func register(_ descriptor: DomainDescriptor) {
        entries.withLock { $0[descriptor.id] = descriptor }
    }

    public func descriptor(for id: String) -> DomainDescriptor? {
        entries.withLock { $0[id] }
    }

    public func allDescriptors() -> [DomainDescriptor] {
        entries.withLock { dict in
            dict.keys.sorted().compactMap { dict[$0] }
        }
    }
}

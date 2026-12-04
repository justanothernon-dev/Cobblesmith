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

/// Warm Permission Host hooks a registered domain contributes to neutral host startup.
/// A handler returns `nil` when the request belongs to another domain.
public struct DomainHostHooks: Sendable {
    public typealias OneShotHandler = @Sendable (PermissionHostWireRequest, PermissionHostRequestContext)
        async throws -> PermissionHostWireResponse?
    public typealias StreamHandler = @Sendable (PermissionHostWireRequest, PermissionHostRequestContext,
                                                @escaping @Sendable (String) -> Void) async throws -> Int32?

    public var oneShotHandler: OneShotHandler?
    public var streamHandler: StreamHandler?
    public var onDispose: (@Sendable () async throws -> Void)?
    public var onConfigReload: (@Sendable (SmithConfig) -> Void)?
    public var onForceCleanup: (@Sendable () throws -> Void)?

    public init(
        oneShotHandler: OneShotHandler? = nil,
        streamHandler: StreamHandler? = nil,
        onDispose: (@Sendable () async throws -> Void)? = nil,
        onConfigReload: (@Sendable (SmithConfig) -> Void)? = nil,
        onForceCleanup: (@Sendable () throws -> Void)? = nil
    ) {
        self.oneShotHandler = oneShotHandler
        self.streamHandler = streamHandler
        self.onDispose = onDispose
        self.onConfigReload = onConfigReload
        self.onForceCleanup = onForceCleanup
    }
}

/// Self-registration descriptor declared by each Apple domain module.
public struct DomainDescriptor: Sendable {
    public let id: String
    public let writeLane: String?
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
    public let makeWarmService: (@Sendable () -> any Sendable)?
    public let inspectDiagnostics: (@Sendable (DoctorExecutionMode, any SystemEnvironment) -> [DomainDoctorDiagnostic])?
    public var hostHooks = DomainHostHooks()

    public init(
        id: String,
        writeLane: String? = nil,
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
        makeWarmService: (@Sendable () -> any Sendable)? = nil,
        inspectDiagnostics: (@Sendable (
            DoctorExecutionMode, any SystemEnvironment
        ) -> [DomainDoctorDiagnostic])? = nil
    ) {
        self.id = id
        self.writeLane = writeLane
        self.capabilityLevels = capabilityLevels
        self.requiresScopedAccounts = requiresScopedAccounts
        self.allowDirect = allowDirect
        self.inspectPermissions = inspectPermissions
        self.authorizePermissions = authorizePermissions
        self.validateConfig = validateConfig
        self.hostIdleTimeout = hostIdleTimeout
        self.makeWarmService = makeWarmService
        self.inspectDiagnostics = inspectDiagnostics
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

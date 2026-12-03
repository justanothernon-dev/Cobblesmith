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

/// Self-registration descriptor declared by each Apple domain module.
public struct DomainDescriptor: Sendable {
    public let id: String
    public let writeLane: String?
    public let capabilityLevels: [String]
    public let allowDirect: Bool
    public let inspectPermissions: @Sendable (DoctorExecutionMode, any SystemEnvironment) -> [DomainPermissionProbe]
    public let authorizePermissions: (@Sendable (DoctorExecutionMode, any SystemEnvironment) throws
        -> [DomainAuthorizeOutcome])?
    public let validateConfig: (@Sendable (Data, URL) throws -> Void)?
    public let makeWarmService: (@Sendable () -> any Sendable)?

    public init(
        id: String,
        writeLane: String? = nil,
        capabilityLevels: [String] = ["r", "rw"],
        allowDirect: Bool = true,
        inspectPermissions: @escaping @Sendable (
            DoctorExecutionMode, any SystemEnvironment
        ) -> [DomainPermissionProbe] = { _, _ in [] },
        authorizePermissions: (@Sendable (
            DoctorExecutionMode, any SystemEnvironment
        ) throws -> [DomainAuthorizeOutcome])? = nil,
        validateConfig: (@Sendable (Data, URL) throws -> Void)? = nil,
        makeWarmService: (@Sendable () -> any Sendable)? = nil
    ) {
        self.id = id
        self.writeLane = writeLane
        self.capabilityLevels = capabilityLevels
        self.allowDirect = allowDirect
        self.inspectPermissions = inspectPermissions
        self.authorizePermissions = authorizePermissions
        self.validateConfig = validateConfig
        self.makeWarmService = makeWarmService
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

public extension PermissionSummary {
    init(_ entries: [String: String]) {
        self.init(
            contacts: .granted,
            fullDiskAccess: .granted,
            accessibility: .granted,
            automation: .onDemand
        )
    }
}

public extension DoctorService {
    init(
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        registry: DomainRegistry
    ) {
        self.init(environment: environment)
    }
}

public extension SmithConfigLoader {
    static func load(from url: URL?, registry: DomainRegistry) throws -> SmithConfig {
        try load(from: url)
    }
}

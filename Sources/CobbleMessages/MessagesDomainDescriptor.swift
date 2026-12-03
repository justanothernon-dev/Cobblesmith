import Foundation
import SmithCore

/// Self-registration descriptor for Apple Messages.
public enum CobbleMessagesDomain {
    public static let descriptor = DomainDescriptor(
        id: "messages",
        writeLane: "messages",
        capabilityLevels: ["r", "rw"],
        allowDirect: true,
        inspectPermissions: { _, _ in [] },
        inspectDiagnostics: { _, environment in
            guard environment.isLiveEnvironment else { return [] }
            let pids = LiveWriteHostRuntime().detectOrphanedSecondaryPIDs()
            guard !pids.isEmpty, let payload = try? JSONEncoder().encode(pids) else { return [] }
            return [DomainDoctorDiagnostic(key: "orphanedMessagesPids", payload: payload)]
        }
    )

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
    }
}

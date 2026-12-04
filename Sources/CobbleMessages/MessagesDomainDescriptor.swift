import Foundation
import SmithCore

/// Self-registration descriptor for Apple Messages.
public enum CobbleMessagesDomain {
    /// The doctor key carrying PIDs of hidden Messages instances no running host owns.
    static let orphanedInstancesKey = "orphanedMessagesPids"

    public static let descriptor = DomainDescriptor(
        id: "messages",
        writeLane: "messages",
        capabilityLevels: ["r", "rw"],
        allowDirect: true,
        inspectPermissions: { _, _ in [] },
        validateConfig: CobbleMessagesConfig.validate,
        hostIdleTimeout: CobbleMessagesConfig.hostIdleTimeout,
        inspectDiagnostics: { _, environment in
            let pids = environment.isLiveEnvironment ? LiveWriteHostRuntime().detectOrphanedSecondaryPIDs() : []
            return [orphanedInstancesDiagnostic(pids)]
        }
    )

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
    }

    /// Always reports the list, empty when clean, so `cobble doctor --full` keeps the key.
    static func orphanedInstancesDiagnostic(_ pids: [Int32]) -> DomainDoctorDiagnostic {
        let sorted = Array(Set(pids)).sorted()
        var remediations: [String] = []
        if !sorted.isEmpty {
            let list = sorted.map(String.init).joined(separator: ", ")
            let noun = sorted.count == 1 ? "process" : "processes"
            remediations = ["Found orphaned hidden Messages \(noun) (PID \(list)). Run cobble stop-host to reclaim."]
        }
        return DomainDoctorDiagnostic(
            key: orphanedInstancesKey, payload: try? JSONEncoder().encode(sorted), remediations: remediations
        )
    }
}

public extension DoctorReport {
    /// PIDs of hidden Messages instances left behind by a host that no longer runs.
    var orphanedMessagesPids: [Int32] {
        diagnostic([Int32].self, forKey: CobbleMessagesDomain.orphanedInstancesKey) ?? []
    }
}

import Foundation
import SmithCore

/// Registers the read-only `voicemail` domain (`voicemail:r`, `allowDirect: false`) in `DomainRegistry`.
public enum CobbleVoicemailDomain {
    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(DomainDescriptor(
            id: "voicemail",
            writeLane: nil,
            capabilityLevels: ["r"],
            allowDirect: false,
            requiresScopedAccounts: false,
            inspectDiagnostics: { _, _ in [] }
        ))
    }
}

import Foundation
import SmithCore

/// Registers the read-only `calls` domain (`calls:r`, `allowDirect: false`) in `DomainRegistry`.
public enum CobbleCallsDomain {
    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(DomainDescriptor(
            id: "calls",
            writeLane: nil,
            capabilityLevels: ["r"],
            allowDirect: false,
            requiresScopedAccounts: false,
            inspectDiagnostics: { _, _ in [] }
        ))
    }
}

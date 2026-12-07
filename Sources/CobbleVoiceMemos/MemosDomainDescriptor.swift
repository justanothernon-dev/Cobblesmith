import Foundation
import SmithCore

/// Self-registration descriptor for Apple Voice Memos.
public enum CobbleMemosDomain {
    public static let descriptor = DomainDescriptor(
        id: "memos",
        writeLane: nil,
        capabilityLevels: ["r"],
        allowDirect: true,
        inspectPermissions: { _, _ in [] }
    )

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
    }
}

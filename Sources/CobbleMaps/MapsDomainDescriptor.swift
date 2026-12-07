import SmithCore

public enum CobbleMapsDomain {
    public static let descriptor = DomainDescriptor(id: "maps", capabilityLevels: ["r", "paid"])

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
    }
}

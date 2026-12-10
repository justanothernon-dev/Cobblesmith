import CGeoServices
import SmithCore

struct MapsTransitBridgeHealth: Encodable, Sendable, Equatable {
    let departuresAvailable: Bool
    let transitAvailable: Bool
    let missingSelectors: [String]
}

struct MapsDoctorPayload: Encodable, Sendable, Equatable {
    let transitBridge: MapsTransitBridgeHealth
}

public enum CobbleMapsDomain {
    public static let descriptor = makeDescriptor()

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
    }

    static func makeDescriptor(probeHealth: (@Sendable () -> MapsTransitBridgeHealth)? = nil) -> DomainDescriptor {
        DomainDescriptor(
            id: "maps", allowDirect: true,
            inspectDiagnostics: { _, environment, _ in
                let health: MapsTransitBridgeHealth
                if let probeHealth {
                    health = probeHealth()
                } else if environment.isLiveEnvironment {
                    let probe = CGSBridge.probeSelectorHealth()
                    health = MapsTransitBridgeHealth(
                        departuresAvailable: probe.departuresAvailable,
                        transitAvailable: probe.transitAvailable,
                        missingSelectors: probe.missingSelectors)
                } else {
                    return []
                }
                guard let payload = try? SmithRenderer.makeEncoder().encode(MapsDoctorPayload(transitBridge: health))
                else { return [] }
                let remediations = health.departuresAvailable && health.transitAvailable
                    ? [] : ["Check whether an updated cobble supports Apple Maps transit on this macOS version."]
                return [DomainDoctorDiagnostic(key: "maps", payload: payload, remediations: remediations)]
            })
    }
}

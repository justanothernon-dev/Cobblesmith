import SmithTestSupport
import Foundation
import SmithCore
import Testing

@Suite("Doctor JSON Compatibility")
struct DoctorJSONCompatibilityTests {
    private static let snapshot = SystemSnapshot(
        bundleIdentifier: "dev.cobblesmith.Cobblesmith",
        appBundlePath: "/Applications/Cobblesmith.app",
        executionMode: .permissionHost,
        signatureKind: .localCertificate,
        signingIdentity: "Cobblesmith Local Code Signing",
        entitlements: [],
        permissions: PermissionSummary(
            contacts: .granted, fullDiskAccess: .granted, accessibility: .granted, automation: .onDemand
        ),
        phoneNumberMetadataReady: true,
        bundledSkills: []
    )

    private static func registry(reporting pids: [Int32], remediations: [String] = []) -> DomainRegistry {
        DomainRegistry(descriptors: [
            DomainDescriptor(id: "messages", inspectDiagnostics: { _, _ in
                [DomainDoctorDiagnostic(key: "orphanedMessagesPids", payload: try? JSONEncoder().encode(pids),
                                        remediations: remediations)]
            })
        ])
    }

    private func doctorJSON(_ registry: DomainRegistry, view: OutputView) throws -> [String: Any] {
        let report = try DoctorService(
            environment: FixtureSystemEnvironment(snapshot: Self.snapshot), registry: registry
        ).evaluate(executionMode: .permissionHost, view: view)
        let data = try SmithRenderer.renderSingleton(report).stdout
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("A domain's inspectDiagnostics still fills the top-level orphanedMessagesPids doctor key")
    func domainDiagnosticFillsTopLevelOrphanKey() throws {
        let step = "Found orphaned hidden Messages process (PID 41001). Run cobble stop-host to reclaim."
        let json = try doctorJSON(Self.registry(reporting: [41_001], remediations: [step]), view: .summary)

        #expect(json["orphanedMessagesPids"] as? [Int] == [41_001])
        #expect(json["healthy"] as? Bool == false)
        #expect(json["remediations"] as? [String] == [step])
    }

    @Test("With no orphans the key stays an empty list in --view full and drops from summary output")
    func emptyOrphanListKeepsItsShape() throws {
        let registry = Self.registry(reporting: [])

        let full = try doctorJSON(registry, view: .full)
        #expect((full["orphanedMessagesPids"] as? [Int])?.isEmpty == true)
        #expect(full["healthy"] as? Bool == true)

        let summary = try doctorJSON(registry, view: .summary)
        #expect(summary["orphanedMessagesPids"] == nil)
        #expect(summary["healthy"] as? Bool == true)
    }
}

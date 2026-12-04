import SmithTestSupport
@testable import CobbleMessages
import Foundation
import SmithCore
import Testing

@Suite("Messages Doctor Diagnostics")
struct MessagesDoctorDiagnosticTests {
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

    @Test("Messages reports orphaned hidden instances with the stop-host remediation")
    func orphanedInstancesCarryPidsAndRemediation() throws {
        let one = CobbleMessagesDomain.orphanedInstancesDiagnostic([41_001])
        #expect(one.key == "orphanedMessagesPids")
        #expect(try JSONDecoder().decode([Int32].self, from: #require(one.payload)) == [41_001])
        #expect(one.remediations == [
            "Found orphaned hidden Messages process (PID 41001). Run cobble stop-host to reclaim."
        ])

        let several = CobbleMessagesDomain.orphanedInstancesDiagnostic([41_002, 41_001, 41_002])
        #expect(try JSONDecoder().decode([Int32].self, from: #require(several.payload)) == [41_001, 41_002])
        #expect(several.remediations == [
            "Found orphaned hidden Messages processes (PID 41001, 41002). Run cobble stop-host to reclaim."
        ])

        let clean = CobbleMessagesDomain.orphanedInstancesDiagnostic([])
        #expect(try JSONDecoder().decode([Int32].self, from: #require(clean.payload)).isEmpty)
        #expect(clean.remediations.isEmpty)
    }

    @Test("doctor keeps the top-level orphanedMessagesPids key through the registered Messages domain")
    func doctorKeepsTopLevelOrphanKey() throws {
        let report = try DoctorService(
            environment: FixtureSystemEnvironment(snapshot: Self.snapshot),
            registry: DomainRegistry(descriptors: [CobbleMessagesDomain.descriptor])
        ).evaluate(executionMode: .permissionHost)

        #expect(report.healthy)
        #expect(report.orphanedMessagesPids.isEmpty)
        let full = try SmithJSON.encodeToString(report, full: true)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(full.utf8)) as? [String: Any])
        #expect((json["orphanedMessagesPids"] as? [Int])?.isEmpty == true)
        #expect(!(try SmithJSON.encodeToString(report)).contains("orphanedMessagesPids"))
    }
}

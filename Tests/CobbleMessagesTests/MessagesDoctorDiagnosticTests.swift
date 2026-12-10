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

    @Test("Messages reports orphaned hidden instances no app holds a lease on, with a quit remediation")
    func orphanedInstancesCarryPidsAndRemediation() throws {
        let one = CobbleMessagesDomain.orphanedInstancesDiagnostic([41_001])
        #expect(one.key == "orphanedMessagesPids")
        #expect(try JSONDecoder().decode([Int32].self, from: #require(one.payload)) == [41_001])
        #expect(one.remediations == [
            "Found orphaned hidden Messages process (PID 41001) that no app holds a lease on. "
                + "Quit it in Activity Monitor."
        ])

        let several = CobbleMessagesDomain.orphanedInstancesDiagnostic([41_002, 41_001, 41_002])
        #expect(try JSONDecoder().decode([Int32].self, from: #require(several.payload)) == [41_001, 41_002])
        #expect(several.remediations == [
            "Found orphaned hidden Messages processes (PID 41001, 41002) that no app holds a lease on. "
                + "Quit them in Activity Monitor."
        ])

        let clean = CobbleMessagesDomain.orphanedInstancesDiagnostic([])
        #expect(try JSONDecoder().decode([Int32].self, from: #require(clean.payload)).isEmpty)
        #expect(clean.remediations.isEmpty)
    }

    @Test("doctor keeps the top-level orphanedMessagesPids key through the registered Messages domain")
    func doctorKeepsTopLevelOrphanKey() throws {
        let fullReport = try DoctorService(
            environment: FixtureSystemEnvironment(snapshot: Self.snapshot),
            registry: DomainRegistry(descriptors: [CobbleMessagesDomain.descriptor])
        ).evaluate(executionMode: .permissionHost, view: .full)

        #expect(fullReport.healthy)
        #expect(fullReport.orphanedMessagesPids.isEmpty)
        let fullData = try SmithRenderer.renderSingleton(fullReport).stdout
        let json = try #require(try JSONSerialization.jsonObject(with: fullData) as? [String: Any])
        #expect((json["orphanedMessagesPids"] as? [Int])?.isEmpty == true)

        let summaryReport = try DoctorService(
            environment: FixtureSystemEnvironment(snapshot: Self.snapshot),
            registry: DomainRegistry(descriptors: [CobbleMessagesDomain.descriptor])
        ).evaluate(executionMode: .permissionHost, view: .summary)
        let summaryData = try SmithRenderer.renderSingleton(summaryReport).stdout
        let summaryText = try #require(String(data: summaryData, encoding: .utf8))
        #expect(!summaryText.contains("orphanedMessagesPids"))
    }
}

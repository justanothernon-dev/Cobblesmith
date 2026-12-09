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
            DomainDescriptor(id: "messages", inspectDiagnostics: { _, _, _ in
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

    @Test("The ml object always carries its non-optional fields and omits absent optionals in both views")
    func mlObjectKeepsItsShapeWhenCobbleMLIsAbsent() throws {
        for view in [OutputView.summary, .full] {
            let json = try doctorJSON(Self.registry(reporting: []), view: view)
            let mlReport = try #require(json["ml"] as? [String: Any])
            #expect(mlReport["versionMatches"] as? Bool == false)
            #expect((mlReport["traits"] as? [String])?.isEmpty == true)
            #expect((mlReport["licenses"] as? [String])?.isEmpty == true)
            #expect((mlReport["cachedModels"] as? [String])?.isEmpty == true)
            #expect(mlReport["binaryPath"] == nil && mlReport["commit"] == nil)
            let listener = try #require(mlReport["listener"] as? [String: Any])
            #expect(listener["running"] as? Bool == false && listener["plistInstalled"] is Bool)
            #expect(listener["pid"] == nil && listener["health"] == nil)
            #expect((mlReport["semanticIndex"] as? [String: Any])?["present"] is Bool)
            #expect(json["healthy"] as? Bool == true)
        }
    }

    @Test("An installed cobble-ml reports its commit, traits and licenses, and only a commit mismatch is unhealthy")
    func mlObjectReportsInstalledRuntimeAndFlagsCommitMismatch() throws {
        func report(commit: String, traits: [String]) throws -> DoctorReport {
            try DoctorService(
                environment: FixtureSystemEnvironment(snapshot: Self.snapshot), registry: DomainRegistry()
            ).evaluate(executionMode: .permissionHost, mlRuntime: MLRuntimeObservation(
                binaryPath: "/opt/cobble/cobble-ml", commit: commit, traits: traits, cachedModels: ["parakeet-ultra"]
            ))
        }

        let matching = try report(commit: SmithCore.buildCommit, traits: ["Diarizer"])
        #expect(matching.mlRuntime.versionMatches && matching.healthy)
        #expect(matching.mlRuntime.licenses == ["Apache-2.0", "MIT"])
        #expect(matching.mlRuntime.cachedModels == ["parakeet-ultra"])
        let decoded = try JSONDecoder().decode(
            DoctorReport.self, from: SmithRenderer.renderSingleton(matching).stdout
        )
        #expect(decoded.mlRuntime == matching.mlRuntime)
        #expect(decoded.domainDiagnostics["ml"] == nil)

        let stale = try report(commit: "0000000stale", traits: ["Diarizer", "MLAudioTTS"])
        #expect(!stale.mlRuntime.versionMatches && !stale.healthy)
        #expect(stale.mlRuntime.licenses == ["Apache-2.0", "CC-BY-SA-4.0", "GPL-3.0-or-later", "MIT"])
        #expect(stale.remediations.contains { $0.contains("cobble-ml") })
    }
}

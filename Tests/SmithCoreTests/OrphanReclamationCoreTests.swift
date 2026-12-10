import SmithTestSupport
import Foundation
import SmithCore
import Testing

@Suite("Orphan Reclamation Core Integration")
struct OrphanReclamationCoreTests {
    private func healthySnapshot() -> SystemSnapshot {
        SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: [],
            permissions: PermissionSummary(
                contacts: .granted,
                fullDiskAccess: .granted,
                accessibility: .granted,
                automation: .onDemand
            ),
            phoneNumberMetadataReady: true,
            bundledSkills: []
        )
    }

    private static func registry(reporting pids: [Int32]) -> DomainRegistry {
        DomainRegistry(descriptors: [
            DomainDescriptor(id: "mock_notes", inspectDiagnostics: { _, _, _ in
                let steps = pids.isEmpty ? [] : ["Run cobble stop-host to reclaim PID \(pids[0])."]
                return [DomainDoctorDiagnostic(key: "mockOrphans", payload: try? JSONEncoder().encode(pids),
                                               remediations: steps)]
            })
        ])
    }

    @Test("Doctor passively reports a domain's orphaned processes with that domain's remediation")
    func doctorReportsDomainOrphansPassively() throws {
        let environment = FixtureSystemEnvironment(snapshot: healthySnapshot())

        let degraded = try DoctorService(
            environment: environment, registry: Self.registry(reporting: [41_001])
        ).evaluate(executionMode: .permissionHost)

        #expect(!degraded.healthy)
        #expect(degraded.diagnostic([Int32].self, forKey: "mockOrphans") == [41_001])
        #expect(degraded.remediations == ["Run cobble stop-host to reclaim PID 41001."])

        let healthy = try DoctorService(
            environment: environment, registry: Self.registry(reporting: [])
        ).evaluate(executionMode: .permissionHost)

        #expect(healthy.healthy)
        #expect(healthy.diagnostic([Int32].self, forKey: "mockOrphans") == [])
        let data = try SmithRenderer.renderSingleton(healthy).stdout
        let json = String(bytes: data, encoding: .utf8) ?? ""
        #expect(!json.contains("mockOrphans"))
    }

    @Test("stop-host still runs orphan cleanup when the host state directory does not exist yet")
    func stopHostRunsCleanupWhenStateDirectoryMissing() async throws {
        let missing = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("gm-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let paths = HostTestFixture.paths(in: missing)
        let cleaned = FlagBox()

        let result = try await PermissionHostClient(paths: paths).stopHostAsync(
            force: false, onForceCleanup: { cleaned.set() }
        )

        #expect(result.stopped && !result.wasRunning)
        #expect(cleaned.isSet)
    }
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var isSet: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}

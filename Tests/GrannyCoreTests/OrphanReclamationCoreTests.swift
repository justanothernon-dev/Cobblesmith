import Foundation
import GrannyCore
import Testing

@Suite("Orphan Reclamation Core Integration")
struct OrphanReclamationCoreTests {
    private func healthySnapshot() -> SystemSnapshot {
        SystemSnapshot(
            bundleIdentifier: "dev.grannyswift.Granny",
            appBundlePath: "/Applications/Granny.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "GrannySwift Local Code Signing",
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

    @Test("Doctor passively reports orphaned hidden Messages PIDs with a stop-host remediation")
    func doctorReportsOrphanedHiddenMessagesPassively() throws {
        let environment = FixtureSystemEnvironment(snapshot: healthySnapshot())

        let degraded = try DoctorService(
            environment: environment,
            orphanedMessagesProvider: { [41_001] }
        ).evaluate(executionMode: .permissionHost)

        #expect(!degraded.healthy)
        #expect(degraded.orphanedMessagesPids == [41_001])
        #expect(degraded.remediations.contains { $0.contains("41001") && $0.contains("granny stop-host") })

        let healthy = try DoctorService(
            environment: environment,
            orphanedMessagesProvider: { [] }
        ).evaluate(executionMode: .permissionHost)

        #expect(healthy.healthy)
        #expect(healthy.orphanedMessagesPids.isEmpty)
        let json = try GrannyJSON.encodeToString(healthy, preservingFalseFor: ["healthy"])
        #expect(!json.contains("orphanedMessagesPids"))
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

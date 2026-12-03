import Darwin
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
            orphanedMessagesProvider: { [19_090] }
        ).evaluate(executionMode: .permissionHost)

        #expect(!degraded.healthy)
        #expect(degraded.orphanedMessagesPids == [19_090])
        #expect(degraded.remediations.contains { $0.contains("19090") && $0.contains("granny stop-host") })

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

    @Test("PermissionHostServer runs onStart only after winning the exclusive directory lock")
    func serverOnStartRunsOnlyAfterAcquiringDirectoryLock() async throws {
        let home = try HostTestFixture.makeShortDir(prefix: "onstart")
        defer { try? FileManager.default.removeItem(at: home) }
        let paths = HostTestFixture.paths(in: home)
        let events = EventRecorder()

        let directory = open(home.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        try #require(directory >= 0)
        defer { close(directory) }
        try #require(flock(directory, LOCK_EX | LOCK_NB) == 0)

        let blocked = PermissionHostServer(
            paths: paths, onStart: { events.append("blocked") }, oneShotHandler: { _, _ in .init(exitCode: 0) }
        )
        #expect(throws: POSIXError.self) { try blocked.start() }
        #expect(events.values.isEmpty)

        try #require(flock(directory, LOCK_UN) == 0)
        let server = PermissionHostServer(paths: paths, buildCommit: "os1", onStart: {
            events.append("start")
        }, oneShotHandler: { _, _ in
            events.append("request")
            return .init(exitCode: 0)
        })
        try server.start()
        defer { Task { await server.stop() } }

        _ = try await PermissionHostClient(paths: paths, buildCommit: "os1").sendOneShot(PermissionHostWireRequest(
            kind: .oneShot, lane: .concurrent, buildCommit: "os1",
            callerCwd: home.path, callerInteractiveTTY: false, arguments: ["ping"]
        ))
        #expect(events.values == ["start", "request"])
    }
}

private final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var isSet: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}

private final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    var values: [String] { lock.withLock { items } }
    func append(_ value: String) { lock.withLock { items.append(value) } }
}

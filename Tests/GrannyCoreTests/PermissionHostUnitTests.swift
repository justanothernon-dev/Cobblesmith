import Darwin
import Foundation
import GrannyCore
import Testing

@Suite("PermissionHost Unit Tests")
struct PermissionHostUnitTests {
    @Test("Context detects the Permission Host from bundle, executable path, or environment")
    func contextDetectsPermissionHost() {
        let home = URL(fileURLWithPath: "/tmp/granny-unit-home", isDirectory: true)
        let plainBundle = URL(fileURLWithPath: "/tmp/granny-unit/bin", isDirectory: true)
        func inside(_ environment: [String: String], _ arguments: [String], _ bundle: URL) -> Bool {
            PermissionHostContext.current(
                environment: environment,
                arguments: arguments,
                bundleURL: bundle,
                homeDirectoryURL: home
            ).isRunningInsidePermissionHost
        }

        #expect(!inside([:], ["/tmp/granny-unit/bin/granny", "doctor"], plainBundle))
        #expect(inside([:], ["granny"], URL(fileURLWithPath: "/tmp/granny-unit/Granny.app", isDirectory: true)))
        #expect(inside([:], ["/tmp/granny-unit/Granny.app/Contents/MacOS/granny"], plainBundle))
        #expect(inside(["GRANNY_IN_PERMISSION_HOST": "1"], ["granny"], plainBundle))
        #expect(!inside(["GRANNY_IN_PERMISSION_HOST": "0"], ["granny"], plainBundle))
    }

    @Test("Context resolves the installed bundle from GRANNY_APP_BUNDLE, then the home Applications folder")
    func contextResolvesInstalledBundle() throws {
        let home = try Fixture.makeTempRoot("home")
        defer { try? FileManager.default.removeItem(at: home) }
        let homeApp = home.appendingPathComponent("Applications/Granny.app", isDirectory: true)
        let systemApp = URL(fileURLWithPath: "/Applications/Granny.app", isDirectory: true)
        func resolved(_ environment: [String: String]) -> String? {
            PermissionHostContext.current(
                environment: environment,
                arguments: ["granny"],
                bundleURL: home,
                homeDirectoryURL: home
            ).installedAppBundleURL?.standardizedFileURL.path
        }

        #expect(resolved(["GRANNY_APP_BUNDLE": "/tmp/granny-unit/Custom.app"]) == "/tmp/granny-unit/Custom.app")

        if !FileManager.default.fileExists(atPath: systemApp.path) {
            #expect(resolved([:]) == homeApp.standardizedFileURL.path)
        }

        try FileManager.default.createDirectory(at: homeApp, withIntermediateDirectories: true)
        #expect(resolved([:]) == homeApp.standardizedFileURL.path)
    }

    @Test("ContactCard decodes legacy payloads missing labeledPhones and labeledEmails")
    func contactCardDecodesLegacyPayload() throws {
        let json = """
        {"id":"c1","displayName":"Alex Rivera","givenName":"Alex","familyName":"Rivera",
         "nickname":"","organizationName":"","phoneHandles":["+15550101"],"emailHandles":["alex@example.com"]}
        """
        let decoded = try JSONDecoder().decode(ContactCard.self, from: Data(json.utf8))
        #expect(decoded.phoneHandles == ["+15550101"])
        #expect(decoded.emailHandles == ["alex@example.com"])
        #expect(decoded.labeledPhones.map(\.value) == ["+15550101"])
        #expect(decoded.labeledEmails.map(\.value) == ["alex@example.com"])
    }

    @Test("Concurrent cold callers serialize host spawning so spawner runs once, and cross-commit stop succeeds")
    func concurrentColdCallersSpawnOnceAndCrossCommitStopSucceeds() async throws {
        let dir = try HostTestFixture.makeShortDir(prefix: "once")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = HostTestFixture.paths(in: dir)
        let box = ServerBox()
        let spawner: PermissionHostClient.Spawner = { spawnPaths in
            box.recordSpawn {
                let server = PermissionHostServer(paths: spawnPaths, buildCommit: "v1") { _, _ in
                    .init(exitCode: 0, stdout: Data("ok".utf8))
                }
                try server.start()
                return server
            }
        }
        let clientA = PermissionHostClient(paths: paths, buildCommit: "v1", spawner: spawner)
        let clientB = PermissionHostClient(paths: paths, buildCommit: "v1", spawner: spawner)
        async let resA = clientA.sendOneShot(HostTestFixture.readRequest(commit: "v1", cwd: dir.path))
        async let resB = clientB.sendOneShot(HostTestFixture.readRequest(commit: "v1", cwd: dir.path))
        let (outA, outB) = try await (resA, resB)
        #expect(outA.exitCode == 0 && outB.exitCode == 0)
        #expect(box.spawnCount == 1)

        // A newer commit CLI calling stop-host still stops an older host cleanly via mismatch -> targeted stop.
        let newerClient = PermissionHostClient(paths: paths, buildCommit: "v2")
        let stopped = try await newerClient.stopHostAsync()
        #expect(stopped.stopped && stopped.wasRunning)
        await box.clear()
    }
}

private final class ServerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var server: PermissionHostServer?
    private var spawns = 0

    var spawnCount: Int { lock.withLock { spawns } }

    func recordSpawn(_ start: () throws -> PermissionHostServer) {
        let created = try? start()
        lock.withLock {
            spawns += 1
            if let created { server = created }
        }
    }

    func clear() async {
        let active = lock.withLock { () -> PermissionHostServer? in
            defer { server = nil }
            return server
        }
        await active?.stop()
    }
}

private enum Fixture {
    static func makeTempRoot(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-unit-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

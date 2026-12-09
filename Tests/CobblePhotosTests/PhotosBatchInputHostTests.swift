import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Photos batch ID input stays in the caller")
struct PhotosBatchInputHostTests {
    private static let assetID = "72000000-0000-0000-0000-000000000001"

    @Test("the caller forwards resolved IDs and the Permission Host never opens an input source")
    func callerReadsInput() async throws {
        let cobble = try await TestCLI.buildIfMissing()
        // The Permission Host socket path lives under HOME and must stay short.
        let home = URL(fileURLWithPath: "/tmp/cbi-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let idsFile = home.appendingPathComponent("ids.txt")
        try Data("\(Self.assetID)\n".utf8).write(to: idsFile)
        let host = try await TestPermissionHost.start(executable: cobble, home: home)
        defer { host.stop() }

        // A library that is not the System Photo Library stops every run before PhotoKit changes anything.
        let library = ["--library", home.appendingPathComponent("Other.photoslibrary").path]
        let shapes = [
            ["photos", "album", "add", "Review", "--ids-from", idsFile.path],
            ["photos", "album", "remove", "--ids-from=\(idsFile.path)", "Review"],
            ["photos", "edit", "--ids-from", idsFile.path, "--favorite"]
        ]
        for shape in shapes {
            let run = try await host.run(shape + library)
            // Reaching the library guard proves the forwarded arguments parsed and carried IDs.
            #expect(run.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue, "\(run.stdout)")
        }
        let separated = try await host.run(
            ["photos", "album", "add"] + library + ["--ids-from", idsFile.path, "--", "-Review"]
        )
        #expect(separated.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue, "\(separated.stdout)")

        let client = PermissionHostClient(paths: .default(environment: ["HOME": home.path]))
        let smuggled = PermissionHostWireRequest(
            kind: .oneShot, lane: .serializedWrite(domain: "photos"), buildCommit: SmithCore.buildCommit,
            callerCwd: home.path,
            callerInteractiveTTY: false,
            arguments: ["photos", "album", "add", "Review", "--ids-from", idsFile.path] + library,
            scopeToken: nil
        )
        let refusal = await #expect(throws: SmithError.self) { try await client.sendOneShot(smuggled) }
        #expect(refusal?.code == "usage_error", "\(String(describing: refusal))")
    }
}

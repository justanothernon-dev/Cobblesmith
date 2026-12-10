import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Maps transit CLI and shared boundaries")
struct MapsSlice2AcceptanceTests {
    @Test("Invalid departures and transit requests fail locally before any network lookup")
    func invalidRequestsStayLocal() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cbl-maps-slice2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let transit = ["maps", "transit", "--origin", "40.7484,-73.9857", "--destination", "40.6782,-73.9442"]
        let invalidRequests = [
            ["maps", "departures", "--station", "Central", "--limit", "51", "--wrap-untrusted"],
            ["maps", "departures", "--station", "40.7484,-73.9857"],
            transit + ["--depart-at", "2026-12-07T18:00:00Z", "--arrive-by", "2026-12-07T19:00:00Z"],
            transit + ["--modes", "teleport"]
        ]
        for args in invalidRequests {
            let run = try await TestCLI.runIsolated(binary, args, home: home.path)
            #expect(run.exitCode == SmithExitCode.usageError.rawValue, "Unexpected exit for \(args): \(run.stdout)")
            #expect(run.stderr.isEmpty)
            let json = try #require(try JSONSerialization.jsonObject(with: Data(run.stdout.utf8)) as? [String: Any])
            let error = try #require(json["error"] as? [String: Any])
            #expect(error["code"] as? String == "usage_error")
        }

        let hostSupport = home.appendingPathComponent("Library/Application Support/Cobblesmith", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: hostSupport.path))
    }

    @Test("Maps keeps shared helpers in SmithCore and links no Compression framework")
    func sharedHelpersAndFrameworkBoundary() throws {
        let root = TestCLI.repoRoot
        let fence = try String(
            contentsOf: root.appendingPathComponent("Sources/SmithCore/SmithContentFence.swift"),
            encoding: .utf8
        )
        #expect(fence.contains("public enum SmithContentFence"))
        let wire = try String(
            contentsOf: root.appendingPathComponent("Sources/SmithCore/SmithProtobufWire.swift"),
            encoding: .utf8
        )
        #expect(wire.contains("public struct SmithProtobufWireReader"))

        let manifest = try String(contentsOf: root.appendingPathComponent("Package.swift"), encoding: .utf8)
        #expect(!manifest.contains(#".linkedFramework("Compression")"#))
    }
}

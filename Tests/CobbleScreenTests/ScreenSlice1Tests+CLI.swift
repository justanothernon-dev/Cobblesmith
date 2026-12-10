import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Screen Slice 1 command-line acceptance")
struct ScreenSlice1Tests {
    @Test("S-01 rejects direct window enumeration before attempting Screen Recording")
    func windowsRequiresPermissionHost() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let result = try await TestCLI.runIsolated(binary, ["screen", "windows", "--direct"], home: home.path)
        #expect(result.exitCode == 4)
        #expect(result.stderr.isEmpty)
        let error = try JSONDecoder().decode(SmithErrorEnvelope.self, from: Data(result.stdout.utf8))
        #expect(error.error.code == "direct_not_allowed")
    }

    @Test("MCSM-16 --view stays valid on screen windows")
    func windowsKeepsViewFlag() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let result = try await TestCLI.runIsolated(
            binary, ["screen", "windows", "--view", "full", "--direct"], home: home.path
        )
        // Parsing succeeds, so the command reaches the Permission Host requirement.
        #expect(result.exitCode == 4)
    }

    @Test("S-01 doctor reports passive Screen Recording status")
    func doctorReportsScreenRecording() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let result = try await TestCLI.runIsolated(binary, ["doctor", "--direct", "--view", "full"], home: home.path)
        #expect(result.exitCode == 0)
        #expect(result.stderr.isEmpty)
        let document = try #require(try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        let permissions = try #require(document["permissions"] as? [String: String])
        let status = try #require(permissions["screenRecording"])
        #expect(["granted", "not_determined"].contains(status))
    }
}

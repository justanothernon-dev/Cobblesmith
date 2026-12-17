@testable import cobble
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

    @Test("Wave 2 CLI rejects removed --view, --include-offscreen, --extract-document, and --wrap-untrusted flags")
    func rejectsRemovedFlags() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let removedCases: [[String]] = [
            ["screen", "windows", "--view", "full"],
            ["screen", "windows", "--include-offscreen"],
            ["screen", "capture", "17", "--extract-document"],
            ["screen", "capture"],
            ["screen", "capture", "17", "--app", "Safari"],
            ["screen", "capture", "--title", "Docs"],
            ["screen", "capture", "17", "--wrap-untrusted"],
            ["screen", "capture", "--app", "Safari", "--title", "Docs", "--wrap-untrusted"],
            ["screen", "record", "--duration", "5"],
            ["screen", "record", "17", "--app", "Safari", "--duration", "5"],
            ["screen", "buffer", "start"],
            ["screen", "buffer", "start", "17", "--app", "Safari"]
        ]
        for args in removedCases {
            let result = try await TestCLI.runIsolated(binary, args, home: home.path)
            let label = "`cobble \(args.joined(separator: " "))`"
            #expect(result.exitCode == 2, "Expected exit 2 for \(label)")
            #expect(result.stderr.isEmpty, "Expected empty stderr for \(label)")
            let error = try JSONDecoder().decode(SmithErrorEnvelope.self, from: Data(result.stdout.utf8))
            #expect(error.error.code == "usage_error", "Expected usage_error for \(label)")
        }
    }

    @Test("Wave 2 CLI parses upgraded windows, capture, record, and buffer commands")
    func parsesUpgradedSurface() throws {
        let validCases: [[String]] = [
            ["screen", "windows"],
            ["screen", "windows", "--app", "Safari", "--on-screen", "--limit", "20"],
            ["screen", "capture", "--app", "Safari"],
            ["screen", "capture", "--app", "Safari", "--title", "Docs"],
            ["screen", "capture", "17", "--no-ocr"],
            ["screen", "record", "--app", "Safari", "--duration", "5"],
            ["screen", "record", "17", "--duration", "10", "--out", "/tmp/clip.mp4"],
            ["screen", "buffer"],
            ["screen", "buffer", "start", "--app", "Safari"],
            ["screen", "buffer", "start", "17"],
            ["screen", "buffer", "export", "--stop"],
            ["screen", "buffer", "export", "--seconds", "10", "--out", "/tmp/replay.mp4"],
            ["screen", "buffer", "stop"]
        ]
        for args in validCases {
            let parsed = try Cobble.parseAsRoot(args)
            #expect(parsed is any CobbleCommand, "Expected CobbleCommand for `cobble \(args.joined(separator: " "))`")
        }
        let bareBuffer = try Cobble.parseAsRoot(["screen", "buffer"])
        #expect(bareBuffer is ScreenBufferStatusCommand)
    }

    @Test("S-01 doctor reports passive Screen Recording status")
    func doctorReportsScreenRecording() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let result = try await TestCLI.runIsolated(binary, ["doctor", "--direct"], home: home.path)
        #expect(result.exitCode == 0)
        #expect(result.stderr.isEmpty)
        let document = try #require(try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        let permissions = try #require(document["permissions"] as? [String: String])
        let status = try #require(permissions["screenRecording"])
        #expect(["granted", "not_determined"].contains(status))
    }
}

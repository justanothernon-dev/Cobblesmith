import Foundation
import SmithTestSupport
import Testing

@Suite("Screen Offscreen Capture and Target Pruning Acceptance Lock")
struct ScreenPruningAcceptanceLockTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("MCSM-16: CLI rejects removed --audio on record/buffer start and removed --view on screen capture")
    func cliRejectsRemovedAudioAndCaptureViewFlags() async throws {
        let bin = try await TestCLI.buildIfMissing()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("screen-lock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let cases: [[String]] = [
            ["screen", "record", "101", "--duration", "5", "--out", "/tmp/clip.mp4", "--audio"],
            ["screen", "buffer", "start", "101", "--audio"],
            ["screen", "capture", "101", "--out", "/tmp/shot.jpg", "--view", "full"]
        ]
        for args in cases {
            let result = try await TestCLI.runIsolated(bin, args, home: home.path)
            #expect(result.exitCode == 2, "Expected exit 2 for `cobble \(args.joined(separator: " "))`")
        }
    }

    @Test("MCSM-14/15/16/17: Offscreen lookup, opaque ScreenTarget, zero Live downcasts, named errors, duration")
    func screenModuleStructuralContracts() throws {
        let screenDir = repoRoot.appendingPathComponent("Sources/CobbleScreen", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: screenDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        var combined = ""
        for file in files {
            let content = try String(contentsOf: file, encoding: .utf8)
            #expect(!content.contains("as? Live"), "Unexpected Live downcast in \(file.lastPathComponent)")
            #expect(!content.contains("ScreenVideoGate"), "Unexpected ScreenVideoGate in \(file.lastPathComponent)")
            #expect(!content.contains("ScreenDisplayInfo"), "Unexpected ScreenDisplayInfo in \(file.lastPathComponent)")
            #expect(
                !content.contains("ScreenShareableSnapshot"),
                "Unexpected ScreenShareableSnapshot in \(file.lastPathComponent)"
            )
            #expect(!content.contains("hasActiveSession("), "Unexpected hasActiveSession in \(file.lastPathComponent)")
            combined += "\n" + content
        }

        #expect(combined.contains("protocol ScreenBackend"))
        #expect(combined.contains("struct ScreenTarget"))
        #expect(combined.contains("enum ScreenCaptureGeometry"))
        #expect(combined.contains("enum ScreenVideoDuration"))
        #expect(combined.contains("NSApplication.shared"))
        #expect(combined.contains("captureTimedOut"))
        #expect(combined.contains("SCStreamError.Code"))
        #expect(!combined.contains("-3818"))
        #expect(combined.contains("capturesAudio = false"))
        #expect(combined.contains("captureMicrophone = false"))

        let accessPolicy = try readText("Sources/CobbleScreen/ScreenAccessPolicy.swift")
        #expect(accessPolicy.contains("permittedTarget("))

        let imageEncoder = try readText("Sources/CobbleScreen/ScreenImageEncoder.swift")
        #expect(imageEncoder.contains("capped("))
    }

    private func readText(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }
}

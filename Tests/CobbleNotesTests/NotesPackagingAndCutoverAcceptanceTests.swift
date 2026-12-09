import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Notes Shipped Skill packaging")
struct NotesPackagingAndCutoverAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("S-20c: scripts/install-macos.sh bundles skills/notes/SKILL.md into Cobblesmith.app and links agent skills")
    func installerBundlesAndLinksNotesSkillInIsolatedHome() async throws {
        let cobbleBinary = try await TestCLI.buildIfMissing()
        let binDir = cobbleBinary.deletingLastPathComponent()
        let shortId = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
        let tempHome = URL(fileURLWithPath: "/tmp/cbl-inst-\(shortId)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        var env = ProcessInfo.processInfo.environment
        env["HOME"] = tempHome.path
        env["COBBLE_PREBUILT_BIN_DIR"] = binDir.path
        env["COBBLE_SKIP_LAUNCHSERVICES_SMOKE"] = "1"

        let script = repoRoot.appendingPathComponent("scripts/install-macos.sh")
        let output = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [script.path, "--no-ml", "--sign-identity", "-"],
            environment: env,
            standardInput: .nullDevice
        )
        #expect(output.exitCode == 0, "install-macos.sh failed: \(output.stderr)")

        let bundledSkill = tempHome.appendingPathComponent(
            "Applications/Cobblesmith.app/Contents/Resources/skills/notes/SKILL.md"
        )
        let agentsLink = tempHome.appendingPathComponent(".agents/skills/notes/SKILL.md")
        let claudeLink = tempHome.appendingPathComponent(".claude/skills/notes/SKILL.md")
        #expect(FileManager.default.fileExists(atPath: bundledSkill.path))
        #expect(FileManager.default.fileExists(atPath: agentsLink.path))
        #expect(FileManager.default.fileExists(atPath: claudeLink.path))
    }
}

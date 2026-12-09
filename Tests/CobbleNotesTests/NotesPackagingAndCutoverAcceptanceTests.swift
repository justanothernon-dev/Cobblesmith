import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CobbleNotes Slice 5 Shipped Skill Packaging and apple-notes-mcp Retirement (S-20)")
struct NotesPackagingAndCutoverAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("S-20a: skills/notes/SKILL.md ships with full guidance and zero duplicate or legacy apple-notes files")
    func shippedNotesSkillPresentAndVendoredAppleNotesRemoved() throws {
        let skillURL = repoRoot.appendingPathComponent("skills/notes/SKILL.md")
        #expect(FileManager.default.fileExists(atPath: skillURL.path))
        let skill = try String(contentsOf: skillURL, encoding: .utf8)

        for required in [
            "cobble notes",
            "--view",
            "--wrap-untrusted",
            "--extract-document",
            "--dry-run",
            "--if-revision",
            "note_shared",
            "rich_content_protected",
            "uncertain_write",
            "shortcuts install",
            "cobble reminders",
            "cobble transcribe"
        ] {
            #expect(skill.contains(required), "skills/notes/SKILL.md missing required topic: \(required)")
        }
        #expect(!skill.contains(["", "Users", ""].joined(separator: "/")))
        #expect(!skill.contains(["TSS", ""].joined(separator: "-")))

        for forbiddenPath in [
            ".agents/skills/notes",
            ".claude/skills/notes",
            ".agents/skills/apple-notes",
            ".agents/skills/apple-notes/SKILL.md",
            ".agents/skills/apple-notes/LICENSE",
            ".claude/skills/apple-notes",
            ".agents/mcp_config.json"
        ] {
            let full = repoRoot.appendingPathComponent(forbiddenPath).path
            #expect(!FileManager.default.fileExists(atPath: full), "Expected \(forbiddenPath) to be absent")
        }

        let settingsURL = repoRoot.appendingPathComponent(".claude/settings.json")
        let settingsData = try Data(contentsOf: settingsURL)
        _ = try JSONSerialization.jsonObject(with: settingsData)
        let settingsText = try #require(String(data: settingsData, encoding: .utf8))
        #expect(!settingsText.contains("apple-notes"))
    }

    @Test("S-20b: AGENTS.md, README.md, THIRD_PARTY_NOTICES.md, and ADR 0001 reflect native cobble notes cutover")
    func repositoryDocsAndNoticesReflectCutover() throws {
        let agents = try readRepoFile("AGENTS.md")
        #expect(agents.contains("skills/notes/"))
        #expect(!agents.contains("unless noted below"))
        #expect(!agents.contains("apple-notes-mcp"))

        let readme = try readRepoFile("README.md")
        #expect(readme.contains("cobble notes"))
        #expect(!readme.contains("apple-notes-mcp"))

        let notices = try readRepoFile("THIRD_PARTY_NOTICES.md")
        #expect(notices.contains("sweetrb/apple-notes-mcp"))
        #expect(notices.contains("Permission is hereby granted, free of charge"))
        #expect(!notices.contains(".agents/skills/apple-notes"))

        let adr0001 = try readRepoFile("docs/adr/0001-domain-routes-and-module-layout.md")
        #expect(adr0001.contains("CobbleNotes"))
        #expect(!adr0001.contains("plans to replace the standalone"))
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

    private func readRepoFile(_ relative: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relative), encoding: .utf8)
    }
}

import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CobbleMail Shipped Skill, Docs, Installer, and Public Hygiene Acceptance")
struct MailShippedSkillAndDocsAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Public-safe mail Shipped Skill exists only in skills/mail/SKILL.md with complete Phase 1 boundaries")
    func mailShippedSkillExistsOnlyInSkillsAndDocumentsGrammar() throws {
        let skillURL = repoRoot.appendingPathComponent("skills/mail/SKILL.md")
        let dupAgents = repoRoot.appendingPathComponent(".agents/skills/mail").path
        let dupClaude = repoRoot.appendingPathComponent(".claude/skills/mail").path
        #expect(FileManager.default.fileExists(atPath: skillURL.path))
        #expect(!FileManager.default.fileExists(atPath: dupAgents))
        #expect(!FileManager.default.fileExists(atPath: dupClaude))

        let content = try String(contentsOf: skillURL, encoding: .utf8)
        #expect(content.hasPrefix("---\n"))
        #expect(content.contains("name: mail"))
        let requiredMentions = [
            "cobble mail", "accounts", "mailboxes", "search", "threads", "drafts", "get", "read",
            "attachments save", "index sync", "--wrap-untrusted", "--account", "--all-accounts",
            "mail:r", "--direct", "bodyDownloaded", "bodyState", "indexFreshness",
            "mail_index_not_ready", "skills/texting", "provider-native mail connector"
        ]
        for term in requiredMentions {
            #expect(content.contains(term), "Expected skills/mail/SKILL.md to mention \(term)")
        }
    }

    @Test("README, AGENTS, GLOSSARY, ADR 0011, and installer wire CobbleMail and skills/mail")
    func docsAndInstallerWireMailSkill() async throws {
        let readme = try String(contentsOf: repoRoot.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(readme.contains("CobbleMail") && readme.contains("cobble mail"))
        #expect(readme.contains("skills/mail/SKILL.md"))

        let agents = try String(contentsOf: repoRoot.appendingPathComponent("AGENTS.md"), encoding: .utf8)
        #expect(agents.contains("skills/mail/"))

        let adr = try String(
            contentsOf: repoRoot.appendingPathComponent(
                "docs/adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md"
            ),
            encoding: .utf8
        )
        #expect(adr.contains("CobbleMail") && adr.contains("SmithSQLite"))

        let glossary = try String(contentsOf: repoRoot.appendingPathComponent("GLOSSARY.md"), encoding: .utf8)
        for term in ["**Mail Account**", "**Mailbox**", "**Email**", "**Email Thread**", "**Draft**"] {
            #expect(glossary.contains(term), "Missing \(term) in GLOSSARY.md")
        }

        try await verifyInstallerBundlesAndLinksMailSkill()
    }

    @Test("CobbleMail files, tests, skill, and ADR 0011 pass strict public-repo hygiene checks")
    func mailTrackedFilesPassPublicRepoHygiene() throws {
        let localHome = FileManager.default.homeDirectoryForCurrentUser.path.lowercased()
        let notices = try String(
            contentsOf: repoRoot.appendingPathComponent("THIRD_PARTY_NOTICES.md"),
            encoding: .utf8
        )
        #expect(notices.contains("Copyright 2026 Mattt"))
        #expect(notices.contains("Copyright (c) 2026 Mickael Palma"))

        let pathsToScan = try mailTrackedPaths()
        #expect(!pathsToScan.isEmpty)
        for fileURL in pathsToScan {
            let text = try String(contentsOf: fileURL, encoding: .utf8).lowercased()
            #expect(!text.contains(localHome), "Found local home path in \(fileURL.lastPathComponent)")
        }
    }

    private func verifyInstallerBundlesAndLinksMailSkill() async throws {
        let binary = try await MailHostHarness.locateCobbleBinary()
        let binDir = binary.deletingLastPathComponent()
        let tempHome = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-mail-inst-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        var env = ProcessInfo.processInfo.environment
        env["HOME"] = tempHome.path
        env["COBBLE_PREBUILT_BIN_DIR"] = binDir.path
        env["COBBLE_SKIP_LAUNCHSERVICES_SMOKE"] = "1"
        env["COBBLE_SIGN_IDENTITY"] = "-"
        let output = try await TestProcess.run(
            executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [repoRoot.appendingPathComponent("scripts/install-macos.sh").path],
            environment: env,
            workingDirectory: repoRoot,
            standardInput: .nullDevice
        )
        #expect(output.exitCode == 0, Comment(rawValue: "Installer failed: \(output.stderr)"))

        let bundled = tempHome.appendingPathComponent("Applications/Cobblesmith.app/Contents/Resources/skills/mail")
        let agentLink = tempHome.appendingPathComponent(".agents/skills/mail")
        let claudeLink = tempHome.appendingPathComponent(".claude/skills/mail")
        #expect(FileManager.default.fileExists(atPath: bundled.appendingPathComponent("SKILL.md").path))
        #expect(FileManager.default.fileExists(atPath: agentLink.appendingPathComponent("SKILL.md").path))
        #expect(FileManager.default.fileExists(atPath: claudeLink.appendingPathComponent("SKILL.md").path))
    }

    private func mailTrackedPaths() throws -> [URL] {
        var urls: [URL] = [
            repoRoot.appendingPathComponent("skills/mail/SKILL.md"),
            repoRoot.appendingPathComponent("docs/adr/0011-split-mail-between-sqlite-reads-and-mail-app-writes.md"),
            repoRoot.appendingPathComponent("Sources/cobble/MailCommand.swift"),
            repoRoot.appendingPathComponent("Sources/cobble/SchemaDescriptorsMail.swift")
        ]
        for folder in ["Sources/CobbleMail", "Tests/CobbleMailTests"] {
            let dir = repoRoot.appendingPathComponent(folder, isDirectory: true)
            let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "swift" }
            urls.append(contentsOf: files)
        }
        return urls
    }
}

import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("CobblePhone Shipped Skill, Docs, ADRs, Installer, and Public Hygiene Acceptance")
struct PhoneDocsSkillAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("S-16: skills/phone/SKILL.md exists only under skills/ and documents Call History scopes and boundaries")
    func phoneShippedSkillExistsOnlyInSkillsAndDocumentsCalls() throws {
        let skillURL = repoRoot.appendingPathComponent("skills/phone/SKILL.md")
        let dupAgents = repoRoot.appendingPathComponent(".agents/skills/phone").path
        let dupClaude = repoRoot.appendingPathComponent(".claude/skills/phone").path
        #expect(FileManager.default.fileExists(atPath: skillURL.path))
        #expect(!FileManager.default.fileExists(atPath: dupAgents))
        #expect(!FileManager.default.fileExists(atPath: dupClaude))

        let content = try String(contentsOf: skillURL, encoding: .utf8)
        #expect(content.hasPrefix("---\n"))
        #expect(content.contains("name: phone"))
        for term in [
            "cobble phone calls", "list", "get", "--direct", "direct_not_allowed",
            "full_disk_access_required", "calls_store_not_ready", "ambiguous_contact",
            "cobble phone voicemail", "--query", "voicemail_store_not_ready"
        ] {
            #expect(content.contains(term), "Expected skills/phone/SKILL.md to mention \(term)")
        }
        #expect(!content.contains("calls:r") && !content.contains("voicemail:r"))
        #expect(!content.contains("--view"))
        #expect(!content.contains("voicemail search"))
        #expect(!content.contains("voicemail transcript"))
        #expect(!content.contains("--wrap-untrusted") && !content.contains("untrusted-voicemail-transcript"))
    }

    @Test("S-16: GLOSSARY, ADRs 0001/0004/0006/0012, AGENTS, README:17, cobblesmith-setup, and installer wire phone")
    func glossaryADRsDocsAndInstallerWirePhone() async throws {
        let glossary = try String(contentsOf: repoRoot.appendingPathComponent("GLOSSARY.md"), encoding: .utf8)
        #expect(glossary.contains("## Phone"))
        #expect(glossary.contains("**Call**:"))
        #expect(glossary.contains("**Voicemail**:"))
        #expect(glossary.contains("**Voicemail Mailbox**:"))
        #expect(glossary.contains("apple_voicemail"))
        #expect(glossary.contains("Phone, or FaceTime") || glossary.contains("Phone or FaceTime"))

        let adrFiles = [
            "docs/adr/0001-domain-routes-and-module-layout.md",
            "docs/adr/0004-on-demand-permission-host-and-cli-contract.md",
            "docs/adr/0006-install-and-skill-delivery.md",
            "docs/adr/0012-slim-single-json-output-contract.md"
        ]
        for relative in adrFiles {
            let text = try String(contentsOf: repoRoot.appendingPathComponent(relative), encoding: .utf8)
            #expect(text.contains("2026-12-07"), "Expected dated changelog entry in \(relative)")
            let mentionsPhone = text.contains("CobblePhone") || text.contains("calls") || text.contains("skills/phone")
            #expect(mentionsPhone, "Expected CobblePhone/calls/skills/phone entry in \(relative)")
        }

        let agents = try String(contentsOf: repoRoot.appendingPathComponent("AGENTS.md"), encoding: .utf8)
        #expect(agents.contains("skills/phone/"))

        let readme = try String(contentsOf: repoRoot.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(readme.contains("CobblePhone") && readme.contains("cobble phone calls"))
        #expect(readme.contains("cobble phone voicemail"))
        #expect(readme.contains("skills/phone/SKILL.md"))
        let readmeLines = readme.components(separatedBy: "\n")
        let shippedSkillsLine = readmeLines.first { $0.contains("Both install routes deliver the Shipped Skills") }
        #expect(shippedSkillsLine?.contains("`phone`") == true)

        let setup = try String(
            contentsOf: repoRoot.appendingPathComponent("skills/cobblesmith-setup/SKILL.md"),
            encoding: .utf8
        )
        #expect(setup.contains("Call History") || setup.contains("Phone"))

        try await verifyInstallerBundlesAndLinksPhoneSkill()
    }

    @Test("S-16: CobblePhone sources, tests, ADRs, and skills/phone pass public-repo hygiene scan")
    func cobblePhoneTrackedFilesPassPublicHygiene() throws {
        let localHome = FileManager.default.homeDirectoryForCurrentUser.path.lowercased()
        let trackerPrefix = ["t", "s", "s", "-"].joined()
        let usersPrefix = ["/", "users", "/"].joined()

        for fileURL in try phoneTrackedPaths() {
            let lowered = try String(contentsOf: fileURL, encoding: .utf8).lowercased()
            #expect(!lowered.contains(localHome), "Found local home path in \(fileURL.lastPathComponent)")
            #expect(!lowered.contains(usersPrefix), "Found macOS home prefix in \(fileURL.lastPathComponent)")
            #expect(!lowered.contains(trackerPrefix), "Found private tracker prefix in \(fileURL.lastPathComponent)")
        }
    }

    private func verifyInstallerBundlesAndLinksPhoneSkill() async throws {
        let binary = try await TestCLI.buildIfMissing()
        let binDir = binary.deletingLastPathComponent()
        let tempHome = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-ph-inst-\(UUID().uuidString.prefix(6))", isDirectory: true)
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

        let bundled = tempHome.appendingPathComponent("Applications/Cobblesmith.app/Contents/Resources/skills/phone")
        let agentLink = tempHome.appendingPathComponent(".agents/skills/phone")
        let claudeLink = tempHome.appendingPathComponent(".claude/skills/phone")
        #expect(FileManager.default.fileExists(atPath: bundled.appendingPathComponent("SKILL.md").path))
        #expect(FileManager.default.fileExists(atPath: agentLink.appendingPathComponent("SKILL.md").path))
        #expect(FileManager.default.fileExists(atPath: claudeLink.appendingPathComponent("SKILL.md").path))
    }

    private func phoneTrackedPaths() throws -> [URL] {
        var urls: [URL] = [
            repoRoot.appendingPathComponent("skills/phone/SKILL.md"),
            repoRoot.appendingPathComponent("docs/designs/cobble-phone.md"),
            repoRoot.appendingPathComponent("Sources/cobble/CallsCommand.swift"),
            repoRoot.appendingPathComponent("Sources/cobble/VoicemailCommand.swift")
        ]
        for folder in ["Sources/CobblePhone", "Tests/CobblePhoneTests"] {
            let dir = repoRoot.appendingPathComponent(folder, isDirectory: true)
            if let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) {
                while let url = enumerator.nextObject() as? URL {
                    if url.pathExtension == "swift" {
                        urls.append(url)
                    }
                }
            }
        }
        return urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

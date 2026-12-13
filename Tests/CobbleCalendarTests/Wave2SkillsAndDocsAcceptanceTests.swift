import Foundation
import SmithCore
import SmithTestSupport
import Testing

@Suite("Wave 2 Shipped Skills, Docs, ADR 0001, and Packaging Acceptance")
struct Wave2SkillsAndDocsAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Public-safe calendar and contacts Shipped Skills exist only in skills/ without duplicate repo loading")
    func calendarAndContactsShippedSkillsArePublicSafeAndNonDuplicated() throws {
        let calURL = repoRoot.appendingPathComponent("skills/calendar/SKILL.md")
        let conURL = repoRoot.appendingPathComponent("skills/contacts/SKILL.md")
        #expect(FileManager.default.fileExists(atPath: calURL.path))
        #expect(FileManager.default.fileExists(atPath: conURL.path))

        for name in ["calendar", "contacts"] {
            let agentsPath = repoRoot.appendingPathComponent(".agents/skills/\(name)").path
            let claudePath = repoRoot.appendingPathComponent(".claude/skills/\(name)").path
            #expect(!FileManager.default.fileExists(atPath: agentsPath))
            #expect(!FileManager.default.fileExists(atPath: claudePath))
        }

        let calText = try String(contentsOf: calURL, encoding: .utf8)
        #expect(calText.hasPrefix("---\n"))
        #expect(calText.contains("name: calendar"))
        #expect(calText.contains("cobble calendar"))
        let calTerms = [
            "calendars", "events", "search", "get", "create", "update", "delete", "--span"
        ]
        for term in calTerms {
            #expect(calText.contains(term), "Missing \(term) in skills/calendar/SKILL.md")
        }
        #expect(!calText.lowercased().contains(["", "users", ""].joined(separator: "/")))

        let conText = try String(contentsOf: conURL, encoding: .utf8)
        #expect(conText.hasPrefix("---\n"))
        #expect(conText.contains("name: contacts"))
        #expect(conText.contains("cobble contacts"))
        let conTerms = [
            "find", "get", "duplicates", "create", "update", "delete", "--allow-duplicate",
            "pre-delete `card` snapshot of readable fields", "read-only fields"
        ]
        for term in conTerms {
            #expect(conText.contains(term), "Missing \(term) in skills/contacts/SKILL.md")
        }
        #expect(!conText.lowercased().contains(["", "users", ""].joined(separator: "/")))
    }

    @Test("README.md, AGENTS.md, GLOSSARY.md, and ADR 0001 reflect CobbleCalendar and CobbleContacts")
    func docsGlossaryAndADR0001MatchWave2() throws {
        let readme = try String(contentsOf: repoRoot.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(readme.contains("cobble calendar"))
        #expect(readme.contains("cobble contacts"))

        let agents = try String(contentsOf: repoRoot.appendingPathComponent("AGENTS.md"), encoding: .utf8)
        #expect(agents.contains("skills/calendar/"))
        #expect(agents.contains("skills/contacts/"))

        let glossary = try String(contentsOf: repoRoot.appendingPathComponent("GLOSSARY.md"), encoding: .utf8)
        for term in ["**Calendar Source**", "**Calendar**", "**Event**", "**Occurrence**"] {
            #expect(glossary.contains(term))
        }

        let adr0001 = try String(
            contentsOf: repoRoot.appendingPathComponent("docs/adr/0001-domain-routes-and-module-layout.md"),
            encoding: .utf8
        )
        #expect(adr0001.contains("CobbleCalendar"))
        #expect(adr0001.contains("CobbleContacts"))
    }

    @Test("Installer bundles calendar and contacts Shipped Skills into Cobblesmith.app and links them")
    func installerBundlesCalendarAndContactsSkills() async throws {
        let tempHome = try makeInstallHome()
        defer { try? FileManager.default.removeItem(at: tempHome) }
        guard let result = try await runInstaller(home: tempHome) else { return }
        #expect(result.exitCode == 0, "Installer failed: \(result.stderr)")

        for name in ["calendar", "contacts"] {
            let relSkill = "Applications/Cobblesmith.app/Contents/Resources/skills/\(name)/SKILL.md"
            let bundled = tempHome.appendingPathComponent(relSkill)
            #expect(FileManager.default.fileExists(atPath: bundled.path))
            let agentsDest = try FileManager.default.destinationOfSymbolicLink(
                atPath: tempHome.appendingPathComponent(".agents/skills/\(name)").path
            )
            let claudeDest = try FileManager.default.destinationOfSymbolicLink(
                atPath: tempHome.appendingPathComponent(".claude/skills/\(name)").path
            )
            #expect(agentsDest.contains("Cobblesmith.app/Contents/Resources/skills/\(name)"))
            #expect(claudeDest.contains("Cobblesmith.app/Contents/Resources/skills/\(name)"))
        }
    }

    @Test("Installer bundles messages references and retires Cobblesmith-owned texting links only")
    func installerRetiresOwnedTextingLinksAndKeepsForeignOnes() async throws {
        let fileManager = FileManager.default
        let tempHome = try makeInstallHome()
        defer { try? fileManager.removeItem(at: tempHome) }

        // An earlier install's link into the app bundle (now dangling) and an unrelated link of the same name.
        let bundledSkills = "Applications/Cobblesmith.app/Contents/Resources/skills"
        let ownedLink = tempHome.appendingPathComponent(".agents/skills/texting")
        let foreignLink = tempHome.appendingPathComponent(".claude/skills/texting")
        let foreignTarget = tempHome.appendingPathComponent("other-tool/texting", isDirectory: true)
        try fileManager.createDirectory(at: foreignTarget, withIntermediateDirectories: true)
        for link in [ownedLink, foreignLink] {
            try fileManager.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try fileManager.createSymbolicLink(
            atPath: ownedLink.path,
            withDestinationPath: tempHome.appendingPathComponent("\(bundledSkills)/texting").path
        )
        try fileManager.createSymbolicLink(atPath: foreignLink.path, withDestinationPath: foreignTarget.path)

        guard let result = try await runInstaller(home: tempHome) else { return }
        #expect(result.exitCode == 0, "Installer failed: \(result.stderr)")

        #expect((try? fileManager.destinationOfSymbolicLink(atPath: ownedLink.path)) == nil)
        #expect(try fileManager.destinationOfSymbolicLink(atPath: foreignLink.path) == foreignTarget.path)

        let bundled = tempHome.appendingPathComponent("\(bundledSkills)/messages")
        for relative in ["SKILL.md", "references/watch-and-recovery.md", "references/host-and-config.md"] {
            #expect(fileManager.fileExists(atPath: bundled.appendingPathComponent(relative).path))
        }
        #expect(!fileManager.fileExists(atPath: tempHome.appendingPathComponent("\(bundledSkills)/texting").path))
        for agentDir in [".agents", ".claude"] {
            let destination = try fileManager.destinationOfSymbolicLink(
                atPath: tempHome.appendingPathComponent("\(agentDir)/skills/messages").path
            )
            #expect(destination.contains("Cobblesmith.app/Contents/Resources/skills/messages"))
        }
    }

    private func makeInstallHome() throws -> URL {
        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-w2-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        return tempHome
    }

    private func runInstaller(home tempHome: URL) async throws -> TestProcessOutput? {
        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/cobble"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/cobble")
        ]
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            Issue.record("Expected built cobble binary before installer packaging check")
            return nil
        }

        let scriptURL = repoRoot.appendingPathComponent("scripts/install-macos.sh")
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = tempHome.path
        env["COBBLE_PREBUILT_BIN_DIR"] = binary.deletingLastPathComponent().path
        env["COBBLE_SKIP_LAUNCHSERVICES_SMOKE"] = "1"
        let localBin = tempHome.appendingPathComponent(".local/bin").path
        env["PATH"] = "\(localBin):/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        return try await TestProcess.run(
            executable: URL(fileURLWithPath: "/bin/bash"), arguments: [scriptURL.path, "--sign-identity", "-"],
            environment: env
        )
    }
}

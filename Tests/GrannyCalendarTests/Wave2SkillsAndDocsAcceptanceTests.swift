import Foundation
import GrannyCore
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
        #expect(calText.contains("granny calendar"))
        let calTerms = [
            "calendars", "events", "today", "tomorrow", "week", "next", "past",
            "search", "get", "create", "update", "delete", "--dry-run", "--span"
        ]
        for term in calTerms {
            #expect(calText.contains(term), "Missing \(term) in skills/calendar/SKILL.md")
        }
        #expect(!calText.lowercased().contains("/users/"))

        let conText = try String(contentsOf: conURL, encoding: .utf8)
        #expect(conText.hasPrefix("---\n"))
        #expect(conText.contains("name: contacts"))
        #expect(conText.contains("granny contacts"))
        let conTerms = ["find", "get", "duplicates", "create", "update", "delete", "--dry-run", "--allow-duplicate"]
        for term in conTerms {
            #expect(conText.contains(term), "Missing \(term) in skills/contacts/SKILL.md")
        }
        #expect(!conText.lowercased().contains("/users/"))
    }

    @Test("README.md, AGENTS.md, GLOSSARY.md, and ADR 0001 reflect GrannyCalendar and GrannyContacts")
    func docsGlossaryAndADR0001MatchWave2() throws {
        let readme = try String(contentsOf: repoRoot.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(readme.contains("granny calendar"))
        #expect(readme.contains("granny contacts"))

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
        #expect(adr0001.contains("GrannyCalendar"))
        #expect(adr0001.contains("GrannyContacts"))
    }

    @Test("Installer bundles calendar and contacts Shipped Skills into Granny.app and links them")
    func installerBundlesCalendarAndContactsSkills() throws {
        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-w2-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let candidates = [
            repoRoot.appendingPathComponent(".build/debug/granny"),
            repoRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/granny")
        ]
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            Issue.record("Expected built granny binary before installer packaging check")
            return
        }

        let scriptURL = repoRoot.appendingPathComponent("scripts/install-macos.sh")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [scriptURL.path, "--sign-identity", "-"]
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = tempHome.path
        env["GRANNY_PREBUILT_BIN_DIR"] = binary.deletingLastPathComponent().path
        env["GRANNY_SKIP_LAUNCHSERVICES_SMOKE"] = "1"
        let localBin = tempHome.appendingPathComponent(".local/bin").path
        env["PATH"] = "\(localBin):/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        proc.environment = env
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        #expect(proc.terminationStatus == 0, "Installer failed: \(errText)")

        for name in ["calendar", "contacts"] {
            let relSkill = "Applications/Granny.app/Contents/Resources/skills/\(name)/SKILL.md"
            let bundled = tempHome.appendingPathComponent(relSkill)
            #expect(FileManager.default.fileExists(atPath: bundled.path))
            let agentsDest = try FileManager.default.destinationOfSymbolicLink(
                atPath: tempHome.appendingPathComponent(".agents/skills/\(name)").path
            )
            let claudeDest = try FileManager.default.destinationOfSymbolicLink(
                atPath: tempHome.appendingPathComponent(".claude/skills/\(name)").path
            )
            #expect(agentsDest.contains("Granny.app/Contents/Resources/skills/\(name)"))
            #expect(claudeDest.contains("Granny.app/Contents/Resources/skills/\(name)"))
        }
    }
}

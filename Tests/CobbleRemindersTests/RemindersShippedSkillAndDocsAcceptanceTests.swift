import Foundation
import SmithCore
import CobbleReminders
import Testing

@Suite("Reminders Shipped Skill, Provenance Notices, and Packaging Acceptance")
struct RemindersSkillAndDocsAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Public-safe reminders Shipped Skill exists only in skills/reminders/SKILL.md and covers key workflows")
    func remindersShippedSkillIsPublicSafeAndComplete() throws {
        let skillURL = repoRoot.appendingPathComponent("skills/reminders/SKILL.md")
        let dupAgents = repoRoot.appendingPathComponent(".agents/skills/reminders").path
        let dupClaude = repoRoot.appendingPathComponent(".claude/skills/reminders").path
        #expect(FileManager.default.fileExists(atPath: skillURL.path))
        #expect(!FileManager.default.fileExists(atPath: dupAgents))
        #expect(!FileManager.default.fileExists(atPath: dupClaude))

        let content = try String(contentsOf: skillURL, encoding: .utf8)
        #expect(content.hasPrefix("---\n"))
        #expect(content.contains("name: reminders"))
        #expect(content.contains("cobble reminders"))
        let requiredMentions = [
            "--window today", "--created-today", "--overdue", "--window now", "--from", "--state", "--query",
            "--url", "--section", "--clear", "--completed true", "recurringAdvanced", "retrySafe", "sidebar",
            "reminder_not_found", "list_not_found", "section_not_found", "group_not_found", "account_not_found"
        ]
        for term in requiredMentions {
            #expect(content.contains(term), "Expected skills/reminders/SKILL.md to mention \(term)")
        }
        #expect(!content.contains("--dry-run") && !content.contains("reap-smoke"))
        #expect(!content.lowercased().contains(["", "users", ""].joined(separator: "/")))
        #expect(!content.lowercased().contains("remctl"))
        #expect(!content.lowercased().contains(["tss", ""].joined(separator: "-")))
    }

    @Test("README, cobblesmith-setup, THIRD_PARTY_NOTICES, and UPSTREAM_DONORS record MIT donors cleanly")
    func docsAndThirdPartyNoticesRecordFourMITDonorsWithoutBannedSources() throws {
        let readme = try String(contentsOf: repoRoot.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(readme.contains("CobbleReminders"))
        #expect(readme.contains("cobble reminders"))
        #expect(readme.contains("skills/reminders/SKILL.md"))

        let setupSkill = try String(
            contentsOf: repoRoot.appendingPathComponent("skills/cobblesmith-setup/SKILL.md"), encoding: .utf8
        )
        #expect(setupSkill.contains("Reminders"))

        let notices = try String(
            contentsOf: repoRoot.appendingPathComponent("THIRD_PARTY_NOTICES.md"), encoding: .utf8
        )
        let upstreamDonorsURL = repoRoot.appendingPathComponent("UPSTREAM_DONORS.md")
        #expect(FileManager.default.fileExists(atPath: upstreamDonorsURL.path))
        let donorsMap = try String(contentsOf: upstreamDonorsURL, encoding: .utf8)

        let pinnedHashes = [
            "074c9e63682f9225682c5ba3f4fed5870a8836bf",
            "ac0bcb57edc43c36242a73df81045ecac934cfb0",
            "00dca1caae350fcfb59ee4a6dfc6b93017b198ff",
            "7cae240978216c871bfc4e2127e5256c8903baa6"
        ]
        for hash in pinnedHashes {
            #expect(donorsMap.contains(hash), "Expected UPSTREAM_DONORS.md to pin \(hash)")
        }
        let repos = [
            "viticci/remctl", "omarshahine/apple-pim",
            "johnmatthewtennant/reminderkit-cli", "openclaw/remindctl"
        ]
        for repo in repos {
            #expect(notices.contains(repo), "Missing \(repo) in THIRD_PARTY_NOTICES.md")
            #expect(donorsMap.contains(repo), "Missing \(repo) in UPSTREAM_DONORS.md")
        }

        for checked in [readme, setupSkill, notices, donorsMap] {
            #expect(!checked.lowercased().contains("xiaofeng-han"))
            #expect(!checked.lowercased().contains("apple-mcp"))
            #expect(!checked.lowercased().contains(["", "users", ""].joined(separator: "/")))
        }
    }
}

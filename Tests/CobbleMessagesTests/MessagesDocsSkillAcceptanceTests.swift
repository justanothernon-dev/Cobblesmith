import CobbleMessages
import Foundation
import SmithCore
import Testing

@Suite("Messages Shipped Skill and Docs Acceptance")
struct MessagesDocsSkillAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("skills/texting/SKILL.md is public-safe, non-duplicated, and documents all verbs and write safety rules")
    func textingShippedSkillIsCompleteAndPublicSafe() throws {
        let skillURL = repoRoot.appendingPathComponent("skills/texting/SKILL.md")
        #expect(FileManager.default.fileExists(atPath: skillURL.path))
        #expect(!FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent(".agents/skills/texting").path))
        #expect(!FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent(".claude/skills/texting").path))

        let content = try String(contentsOf: skillURL, encoding: .utf8)
        #expect(content.hasPrefix("---\n"))
        #expect(content.contains("name: texting"))
        #expect(content.contains("description:"))

        let verbs = [
            "unread", "recent", "owe", "thread", "search", "who", "watch",
            "send", "reply", "react", "unreact", "edit", "undo-send", "new",
            "mark-read", "mark-unread", "mute", "unmute", "notify-anyway", "stop-host"
        ]
        for verb in verbs {
            #expect(content.contains(verb), "Missing verb \(verb) in skills/texting/SKILL.md")
        }

        let concepts = [
            "Write Receipt", "Uncertain Write", "--expect-latest", "load-attachment", "--turns", "memberPreview",
            "autoMarkRead", "secondaryIdleTimeout", "unsupported_reaction_modifier", "watch_buffer_overflow"
        ]
        for concept in concepts {
            #expect(content.contains(concept), "Missing \(concept) in skills/texting/SKILL.md")
        }

        let lower = content.lowercased()
        #expect(!lower.contains(["", "users", ""].joined(separator: "/")))
        #expect(!lower.contains("scheduled"))
    }

    @Test("The public client surface quotes thread targets and names a Message's time `at`")
    func publicThreadCommandAndMessageTime() {
        #expect(
            MessagesFormatting.threadCommand(for: "iMessage;-;+14155550101")
                == "cobble messages thread 'iMessage;-;+14155550101'"
        )
        let time: KeyPath<MessageItem, String> = \.at
        #expect(time == \MessageItem.at)
    }

    @Test("README.md and ADR 0002 changelog document Wave 1 CobbleMessages and narrowed SQLite3 helper scope")
    func readmeAndADR0002MatchWave1MessagesScope() throws {
        let readme = try String(contentsOf: repoRoot.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(readme.contains("cobble messages"))
        #expect(readme.contains("texting"))
        #expect(readme.contains("scripts/install-macos.sh"))
        #expect(readme.contains("--no-link-skills"))
        #expect(readme.contains("cobble authorize"))
        #expect(readme.contains("cobble doctor"))

        let adrURL = repoRoot.appendingPathComponent("docs/adr/0002-beeper-as-sole-messages-engine.md")
        let adr = try String(contentsOf: adrURL, encoding: .utf8)
        #expect(adr.contains("## Changelog"))
        #expect(adr.lowercased().contains("scheduled"))
        #expect(adr.lowercased().contains("png"))
    }
}

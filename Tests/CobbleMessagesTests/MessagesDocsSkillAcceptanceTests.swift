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

    @Test("skills/messages is public-safe, non-duplicated, and names the 11 verbs and the write rules")
    func messagesShippedSkillIsCompleteAndPublicSafe() throws {
        let skillDir = repoRoot.appendingPathComponent("skills/messages")
        let skillURL = skillDir.appendingPathComponent("SKILL.md")
        #expect(FileManager.default.fileExists(atPath: skillURL.path))
        for retired in ["skills/texting", ".agents/skills/texting", ".claude/skills/texting",
                        ".agents/skills/messages", ".claude/skills/messages"] {
            #expect(!FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent(retired).path))
        }

        let content = try String(contentsOf: skillURL, encoding: .utf8)
        #expect(content.hasPrefix("---\n"))
        #expect(content.contains("\nname: messages\n"))
        #expect(content.contains("description:"))
        let wordCount = content.split(whereSeparator: \.isWhitespace).count
        #expect(wordCount <= 1_500, "skills/messages/SKILL.md has \(wordCount) words (limit: 1500)")

        // Every public verb appears in a runnable command or inline backtick in the playbook.
        let verbs = [
            "list", "get", "search", "watch", "send", "new", "react", "edit", "unsend", "update", "load-attachment"
        ]
        for verb in verbs {
            let mentioned = content.contains("`\(verb)`") || content.contains("cobble messages \(verb)")
            #expect(mentioned, "Missing verb \(verb) in skills/messages/SKILL.md")
        }
        let inlineConcepts = [
            "--expect-latest", "--reply-to", "--mark-read", "--unread", "--owe",
            "--with", "memberPreview", "nextCommand",
            "references/watch-and-recovery.md", "references/host-and-config.md"
        ]
        for concept in inlineConcepts {
            #expect(content.contains(concept), "Missing \(concept) in skills/messages/SKILL.md")
        }

        // Directory-wide: rare branches live in the conditional references.
        let directory = try ["SKILL.md", "references/watch-and-recovery.md", "references/host-and-config.md"]
            .map { try String(contentsOf: skillDir.appendingPathComponent($0), encoding: .utf8) }
            .joined(separator: "\n")
        let directoryConcepts = [
            "stop-host", "hostIdleTimeout", "autoMarkRead", "secondaryIdleTimeout",
            "watch_buffer_overflow", "unkeyed_reaction_removal"
        ]
        for concept in directoryConcepts {
            #expect(directory.contains(concept), "Missing \(concept) in skills/messages/")
        }

        let retiredTokens = [
            "--direct", "--no-direct", "--view", "--max-turn-messages", "--lines", "--turns", "--chat", "--all",
            "--no-mark-read", "unsupported_sip_on", "notify-anyway", "Conversation GUID", "compatibility:",
            "allowed-tools:"
        ]
        for token in retiredTokens {
            #expect(!directory.contains(token), "Retired token \(token) in skills/messages/")
        }
        let retiredVerb = #"cobble messages (recent|unread|owe|who|thread|reply|unreact|undo-send|"#
            + #"mark-read|mark-unread|mute|unmute)\b"#
        #expect(directory.range(of: retiredVerb, options: .regularExpression) == nil)
        assertNoRetiredWords(in: directory)
    }

    private func assertNoRetiredWords(in directory: String) {
        let lower = directory.lowercased()
        #expect(!lower.contains("tapback"))
        #expect(!lower.contains(["", "users", ""].joined(separator: "/")))
        #expect(!lower.contains("scheduled"))
        #expect(directory.range(of: #"(?<![A-Za-z0-9_])mime(?![A-Za-z0-9_])"#, options: .regularExpression) == nil)
        let withoutButtonLabel = directory.replacingOccurrences(of: "buttons[].label", with: "")
        let labelPattern = #"(?<![A-Za-z0-9_])label(?![A-Za-z0-9_])"#
        #expect(withoutButtonLabel.range(of: labelPattern, options: .regularExpression) == nil)
    }

    @Test("The public client surface quotes thread targets and names a Message's time `at`")
    func publicThreadCommandAndMessageTime() {
        #expect(
            MessagesFormatting.getCommand(for: "iMessage;-;+14155550101")
                == "cobble messages get 'iMessage;-;+14155550101'"
        )
        let time: KeyPath<MessageItem, String> = \.at
        #expect(time == \MessageItem.at)
    }

    @Test("README.md and ADR 0002 changelog document Wave 1 CobbleMessages and narrowed SQLite3 helper scope")
    func readmeAndADR0002MatchWave1MessagesScope() throws {
        let readme = try String(contentsOf: repoRoot.appendingPathComponent("README.md"), encoding: .utf8)
        #expect(readme.contains("cobble messages"))
        #expect(readme.contains("skills/messages/SKILL.md"))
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

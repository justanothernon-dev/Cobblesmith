@testable import cobble
import Foundation
import Testing

private enum SkillMarkdownExtractor {
    static let deniedSubstrings: [String] = [
        "--direct",
        "--no-direct",
        "--view",
        "--max-turn-messages",
        "--lines",
        "--limit",
        "--all",
        "tapback",
        "Conversation GUID",
        "compatibility:",
        "allowed-tools:"
    ]

    static func fencedBashCommands(in text: String) -> [String] {
        var commands: [String] = []
        var inBash = false
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                inBash = !inBash && line.lowercased().hasPrefix("```bash")
                continue
            }
            guard inBash else { continue }
            if let cleaned = normalizeCommandLine(line) {
                commands.append(cleaned)
            }
        }
        return commands
    }

    static func inlineCommands(in text: String) -> [String] {
        var commands: [String] = []
        var inFence = false
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inFence.toggle()
                continue
            }
            guard !inFence else { continue }
            let parts = rawLine.split(separator: "`", omittingEmptySubsequences: false)
            var index = 1
            while index < parts.count {
                if let cleaned = normalizeCommandLine(String(parts[index])) {
                    commands.append(cleaned)
                }
                index += 2
            }
        }
        return commands
    }

    static func normalizeCommandLine(_ raw: String) -> String? {
        let stripped = raw.trimmingCharacters(in: .whitespaces)
        guard stripped.hasPrefix("cobble messages ") || stripped == "cobble messages" else {
            return nil
        }
        guard let withoutComment = stripInlineComment(stripped) else { return nil }
        return withoutComment.trimmingCharacters(in: .whitespaces)
    }

    private static func stripInlineComment(_ line: String) -> String? {
        var result = ""
        var quote: Character?
        var previousWasSpace = true
        for char in line {
            if let active = quote {
                if char == active { quote = nil }
                result.append(char)
                previousWasSpace = false
                continue
            }
            if char == "\"" || char == "'" {
                quote = char
                result.append(char)
                previousWasSpace = false
                continue
            }
            if char == "#" && previousWasSpace { break }
            result.append(char)
            previousWasSpace = char.isWhitespace
        }
        return result.isEmpty ? nil : result
    }

    static func tokenize(_ command: String) throws -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        for char in command {
            if let active = quote {
                if char == active {
                    quote = nil
                } else {
                    current.append(char)
                }
                continue
            }
            if char == "\"" || char == "'" {
                quote = char
                continue
            }
            if char.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
                continue
            }
            current.append(char)
        }
        if quote != nil {
            throw NSError(domain: "SkillMarkdownExtractor", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Unclosed quote in command: \(command)"
            ])
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    static func substitutePlaceholders(_ tokens: [String]) -> [String] {
        tokens.enumerated().map { idx, token in
            guard token.contains("<") && token.contains(">") else { return token }
            let previous = idx > 0 ? tokens[idx - 1] : ""
            if ["--turns", "--limit", "--debounce-ms"].contains(previous) {
                return "2"
            }
            if ["--since", "--before"].contains(previous) {
                return "2026-12-01T00:00:00Z"
            }
            if previous == "--events" {
                return "message.upserted"
            }
            if previous == "--reaction" {
                return "heart"
            }
            if previous == "--file" {
                return "/tmp/photo.png"
            }
            return "sample-value"
        }
    }

    static func hasRetiredToken(in text: String) -> String? {
        let lower = text.lowercased()
        for denied in deniedSubstrings {
            if denied == "tapback" {
                if lower.contains("tapback") { return denied }
            } else if text.contains(denied) {
                return denied
            }
        }
        if text.range(of: #"(?<![A-Za-z0-9_])mime(?![A-Za-z0-9_])"#, options: .regularExpression) != nil {
            return "mime"
        }
        let withoutButtonLabel = text.replacingOccurrences(of: "buttons[].label", with: "")
        let labelPattern = #"(?<![A-Za-z0-9_])label(?![A-Za-z0-9_])"#
        if withoutButtonLabel.range(of: labelPattern, options: .regularExpression) != nil {
            return "label"
        }
        return nil
    }
}

@Suite("Messages Shipped Skill Playbook and CLI Recipe Drift Guard")
struct MessagesSkillRecipeParseTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private var skillDir: URL {
        repoRoot.appendingPathComponent("skills/messages")
    }

    private func readFile(_ relativePath: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(relativePath), encoding: .utf8)
    }

    @Test("Scenario 6: skills/texting is removed, skills/messages references exist, and installer retires texting")
    func scenario6_directoryLayoutAndInstallerCleanup() throws {
        let fileManager = FileManager.default
        #expect(!fileManager.fileExists(atPath: repoRoot.appendingPathComponent("skills/texting").path))
        #expect(fileManager.fileExists(atPath: skillDir.appendingPathComponent("SKILL.md").path))
        let watchPath = skillDir.appendingPathComponent("references/watch-and-recovery.md").path
        #expect(fileManager.fileExists(atPath: watchPath))
        #expect(fileManager.fileExists(atPath: skillDir.appendingPathComponent("references/host-and-config.md").path))

        let installer = try readFile("scripts/install-macos.sh")
        #expect(installer.contains("for retired in mail texting; do"))
    }

    @Test("Scenario 7: Playbook meets frontmatter, word budget, and retired-token rules")
    func scenario7_playbookFrontmatterBudgetAndRetiredTokens() throws {
        let skill = try readFile("skills/messages/SKILL.md")
        let watchRef = try readFile("skills/messages/references/watch-and-recovery.md")
        let hostRef = try readFile("skills/messages/references/host-and-config.md")

        #expect(skill.hasPrefix("---\n"))
        #expect(skill.contains("\nname: messages\n"))
        let wordCount = skill.split(whereSeparator: \.isWhitespace).count
        #expect(wordCount <= 1_500, "SKILL.md has \(wordCount) words (limit: 1500)")

        for (name, content) in [
            ("skills/messages/SKILL.md", skill),
            ("skills/messages/references/watch-and-recovery.md", watchRef),
            ("skills/messages/references/host-and-config.md", hostRef)
        ] {
            let retired = SkillMarkdownExtractor.hasRetiredToken(in: content)
            #expect(retired == nil, "Found retired token \(retired ?? "") in \(name)")
        }
    }

    @Test("Scenario 7: Every cobble messages command in fenced bash and inline spans parses via Cobble.parseAsRoot")
    func scenario7_allSkillRecipesParseAgainstCLI() throws {
        let files = [
            "skills/messages/SKILL.md",
            "skills/messages/references/watch-and-recovery.md",
            "skills/messages/references/host-and-config.md"
        ]
        var parsedCount = 0
        for path in files {
            let content = try readFile(path)
            let commands = SkillMarkdownExtractor.fencedBashCommands(in: content)
                + SkillMarkdownExtractor.inlineCommands(in: content)
            for command in commands {
                let rawTokens = try SkillMarkdownExtractor.tokenize(command)
                guard rawTokens.first == "cobble" else { continue }
                if rawTokens.count >= 3, rawTokens[2].hasPrefix("<") { continue }
                if rawTokens.contains("--help") { continue }
                let args = SkillMarkdownExtractor.substitutePlaceholders(Array(rawTokens.dropFirst()))
                _ = try Cobble.parseAsRoot(args)
                parsedCount += 1
            }
        }
        #expect(parsedCount >= 10, "Expected at least 10 runnable cobble messages recipes, found \(parsedCount)")

        #expect(throws: (any Error).self) {
            _ = try Cobble.parseAsRoot(["messages", "unread", "--view", "full"])
        }
        #expect(throws: (any Error).self) {
            _ = try Cobble.parseAsRoot(["messages", "thread", "chat-1", "--lines", "1"])
        }
        #expect(SkillMarkdownExtractor.hasRetiredToken(in: "cobble messages unread --direct") == "--direct")
    }
}

@testable import cobble
import ArgumentParser
import Foundation
import Testing

private enum MessagesRecipeScanner {
    /// The public verbs; every recipe's third token must be one of them.
    static let publicVerbs: Set<String> = [
        "list", "get", "search", "watch", "send", "new", "react", "edit", "unsend", "update", "load-attachment"
    ]

    static let deniedSubstrings: [String] = [
        "--direct",
        "--no-direct",
        "--view",
        "--max-turn-messages",
        "--lines",
        "--turns",
        "--chat",
        "--no-mark-read",
        "--all",
        "unsupported_sip_on",
        "notify-anyway",
        "tapback",
        "Conversation GUID",
        "compatibility:",
        "allowed-tools:"
    ]

    /// A shell operator outside quotes would split or redirect a copied command (an unquoted `;` in an ID).
    static func unquotedShellOperator(in command: String) -> Character? {
        var quote: Character?
        for char in command {
            if let active = quote {
                if char == active { quote = nil }
                continue
            }
            if char == "\"" || char == "'" {
                quote = char
            } else if ";|&<>$`".contains(char) {
                return char
            }
        }
        return nil
    }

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
            throw NSError(domain: "MessagesRecipeScanner", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Unclosed quote in command: \(command)"
            ])
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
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

/// Finds a `cobble messages` subcommand by its command name.
private enum MessagesRecipeHelp {
    static func subcommand(named name: String) -> ParsableCommand.Type? {
        Messages.configuration.subcommands.first { $0._commandName == name }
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
            let retired = MessagesRecipeScanner.hasRetiredToken(in: content)
            #expect(retired == nil, "Found retired token \(retired ?? "") in \(name)")
        }
    }

    // Proves every runnable example in the skill parses against the real CLI, uses a public verb, quotes its IDs,
    // and that the examples cover the read and write workflows the playbook teaches.
    @Test("Every cobble messages command in the skill parses, uses a public verb and is shell-safe")
    func allSkillRecipesParseAgainstCLI() throws {
        let files = [
            "skills/messages/SKILL.md",
            "skills/messages/references/watch-and-recovery.md",
            "skills/messages/references/host-and-config.md"
        ]
        var verbsSeen = Set<String>()
        var parsed = 0
        for path in files {
            let content = try readFile(path)
            let commands = MessagesRecipeScanner.fencedBashCommands(in: content)
                + MessagesRecipeScanner.inlineCommands(in: content)
            for command in commands {
                let operatorFound = MessagesRecipeScanner.unquotedShellOperator(in: command)
                #expect(operatorFound == nil, "Unquoted shell operator in \(path): \(command)")
                let tokens = try MessagesRecipeScanner.tokenize(command)
                guard tokens.count >= 3 else { continue }
                #expect(MessagesRecipeScanner.publicVerbs.contains(tokens[2]), "Not a public verb: \(command)")
                if tokens.contains("--to") { #expect(tokens[2] == "new", "--to outside new: \(command)") }
                if tokens.contains("--limit") {
                    #expect(["list", "get", "search"].contains(tokens[2]), "--limit outside a read: \(command)")
                }
                verbsSeen.insert(tokens[2])
                if tokens.contains("--help") {
                    // A help recipe must name a real verb: resolve its subcommand, never the generic help command.
                    let help = try #require(MessagesRecipeHelp.subcommand(named: tokens[2]), "\(command)")
                    #expect(help._commandName != "help", "Help recipe names the help command: \(command)")
                    continue
                }
                do {
                    _ = try Cobble.parseAsRoot(Array(tokens.dropFirst()))
                    parsed += 1
                } catch {
                    Issue.record("Recipe does not parse in \(path): \(command) (\(error))")
                }
            }
        }
        #expect(parsed >= 8, "Expected the playbook's examples to parse, parsed \(parsed)")
        #expect(["list", "get", "search", "send", "update", "watch"].allSatisfy(verbsSeen.contains),
                "Examples missing a core workflow: saw \(verbsSeen.sorted())")
    }

    // Proves retired flags fail on the new verbs and retired verbs fail outright, independent of the skill text.
    @Test("Retired verbs and flags are rejected by the parser")
    func retiredGrammarFails() {
        let retiredFlags: [[String]] = [
            ["messages", "list", "--unread", "--view", "full"],
            ["messages", "list", "--lines", "5"],
            ["messages", "list", "--turns", "2"],
            ["messages", "get", "chat-1", "--view", "full"],
            ["messages", "get", "chat-1", "--lines", "1"],
            ["messages", "get", "chat-1", "--turns", "2"],
            ["messages", "watch", "--chat", "chat-1"],
            ["messages", "send", "chat-1", "--to", "chat-1", "--text", "hi"],
            ["messages", "send", "chat-1", "--text", "hi", "--no-mark-read"],
            ["messages", "send", "chat-1", "--text", "hi", "--schedule", "later"],
            ["messages", "react", "chat-1", "--message", "m", "--reaction", "like", "--sticker"]
        ]
        for args in retiredFlags {
            #expect(throws: (any Error).self, "\(args)") { _ = try Cobble.parseAsRoot(args) }
        }
        for verb in [
            "recent", "unread", "owe", "who", "thread", "reply", "unreact", "undo-send",
            "mark-read", "mark-unread", "mute", "unmute", "notify-anyway", "rename-group", "schedule"
        ] {
            #expect(throws: (any Error).self, "\(verb)") { _ = try Cobble.parseAsRoot(["messages", verb, "chat-1"]) }
        }
        #expect(MessagesRecipeScanner.hasRetiredToken(in: "cobble messages list --direct") == "--direct")
        #expect(MessagesRecipeScanner.unquotedShellOperator(in: "cobble messages get iMessage;+;chat1") == ";")
    }
}

@testable import cobble
import Foundation
import Testing

@Suite("Contacts Shipped Skill and CLI Recipe Drift")
struct ContactsSkillAndCLIDriftTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Every cobble command snippet in skills/contacts/SKILL.md parses cleanly through Cobble.parseAsRoot")
    func skillCommandRecipesParseWithoutDrift() throws {
        let skillURL = repoRoot.appendingPathComponent("skills/contacts/SKILL.md")
        let content = try String(contentsOf: skillURL, encoding: .utf8)

        let commands = Self.extractCobbleCommands(from: content)
        #expect(!commands.isEmpty, "Expected runnable `cobble ...` snippets in skills/contacts/SKILL.md")

        var parsedContactsVerbs: Set<String> = []
        for commandLine in commands {
            let tokens = Self.shellSplit(commandLine)
            guard tokens.first == "cobble" else { continue }
            let arguments = Array(tokens.dropFirst())
            #expect(!arguments.isEmpty, "Empty cobble command in snippet: \(commandLine)")
            do {
                _ = try Cobble.parseAsRoot(arguments)
            } catch {
                Issue.record("Failed to parse recipe `\(commandLine)`: \(error)")
            }
            if arguments.first == "contacts", arguments.count >= 2 {
                parsedContactsVerbs.insert(arguments[1])
            }
        }

        let expectedVerbs: Set<String> = ["list", "get", "duplicates", "create", "update", "delete"]
        #expect(parsedContactsVerbs == expectedVerbs)
    }

    @Test("skills/contacts/SKILL.md matches the slim 6-verb surface, stays public-safe, and uses Glossary terms")
    func skillContentContractAndPublicSafety() throws {
        let skillURL = repoRoot.appendingPathComponent("skills/contacts/SKILL.md")
        #expect(FileManager.default.fileExists(atPath: skillURL.path))
        let agentSkill = repoRoot.appendingPathComponent(".agents/skills/contacts").path
        let claudeSkill = repoRoot.appendingPathComponent(".claude/skills/contacts").path
        #expect(!FileManager.default.fileExists(atPath: agentSkill))
        #expect(!FileManager.default.fileExists(atPath: claudeSkill))

        let content = try String(contentsOf: skillURL, encoding: .utf8)
        #expect(content.hasPrefix("---\n"))
        #expect(content.contains("name: contacts"))
        #expect(content.contains("description:"))

        for required in ["list", "get", "duplicates", "create", "update", "delete", "--clear", "--query"] {
            #expect(content.contains(required), "Missing \(required) in skills/contacts/SKILL.md")
        }
        for removed in ["--view", "--note", "contacts find"] {
            #expect(
                !content.contains(removed),
                "Removed surface `\(removed)` still present in skills/contacts/SKILL.md"
            )
        }

        let lower = content.lowercased()
        #expect(!lower.contains(["", "users", ""].joined(separator: "/")))
        #expect(!lower.contains("wrapper app"))
        #expect(!lower.contains("write host"))
    }

    @Test("contacts update validate() rejects invalid flags at CLI parse time before host handoff")
    func updateValidateRejectsInvalidFlagsAtParseTime() {
        let invalidCases: [[String]] = [
            ["contacts", "update", "card-1"],
            ["contacts", "update", "card-1", "--organization", "Northwind", "--clear", "organization"],
            ["contacts", "update", "card-1", "--nickname", ""],
            ["contacts", "update", "card-1", "--given-name", "   "],
            ["contacts", "update", "card-1", "--birthday", ""]
        ]
        for args in invalidCases {
            #expect(throws: (any Error).self, "Expected parse validation failure for \(args)") {
                _ = try Cobble.parseAsRoot(args)
            }
        }
    }

    /// Extracts fenced bash/sh `cobble ...` lines and concrete inline `` `cobble ...` `` commands
    /// (skipping placeholder templates containing `<` or `>`).
    private static func extractCobbleCommands(from markdown: String) -> [String] {
        var commands: [String] = []
        var inFence = false
        for rawLine in markdown.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                inFence.toggle()
                continue
            }
            if inFence {
                if line.hasPrefix("cobble "), !line.contains("<"), !line.contains(">") {
                    commands.append(line)
                }
                continue
            }
            for snippet in inlineCodeSpans(in: rawLine)
                where snippet.hasPrefix("cobble ") && !snippet.contains("<") && !snippet.contains(">") {
                commands.append(snippet)
            }
        }
        return commands
    }

    private static func inlineCodeSpans(in line: String) -> [String] {
        var spans: [String] = []
        var current = ""
        var inside = false
        for char in line {
            if char == "`" {
                if inside {
                    spans.append(current)
                    current = ""
                }
                inside.toggle()
            } else if inside {
                current.append(char)
            }
        }
        return spans
    }

    private static func shellSplit(_ line: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        for char in line {
            if let active = quote {
                if char == active {
                    quote = nil
                } else {
                    current.append(char)
                }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == "#", current.isEmpty {
                break
            } else if char.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }
}

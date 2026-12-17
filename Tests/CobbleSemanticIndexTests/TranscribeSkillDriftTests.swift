@testable import cobble
import Foundation
import Testing

@Suite("Transcribe Shipped Skill CLI Recipe Drift")
struct TranscribeSkillDriftTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Every inline and fenced cobble memos|transcribe|speak recipe in skills/transcribe/SKILL.md parses cleanly")
    func skillRecipesParseWithCobble() throws {
        let skillURL = repoRoot.appendingPathComponent("skills/transcribe/SKILL.md")
        let markdown = try String(contentsOf: skillURL, encoding: .utf8)
        let snippets = Self.extractRecipes(from: markdown)
        #expect(snippets.count >= 15, "Expected at least 15 CLI recipes, found \(snippets.count)")

        for snippet in snippets {
            let tokens = Self.shellTokens(snippet)
            let args = Array(tokens.dropFirst())
            do {
                _ = try Cobble.parseAsRoot(args)
            } catch {
                Issue.record("Failed to parse recipe '\(snippet)': \(error)")
            }
        }
    }

    @Test("Removed memos search, memos transcript, and --view flags are rejected by ArgumentParser")
    func removedSubcommandsAndViewFlagsFailParsing() {
        let rejected: [[String]] = [
            ["memos", "search", "standup"],
            ["memos", "transcript", "42"],
            ["memos", "list", "--view", "full"],
            ["memos", "get", "42", "--view", "summary"],
            ["transcribe", "--view", "full", "clip.m4a"]
        ]
        for args in rejected {
            #expect(throws: (any Error).self, "Expected parse failure for \(args)") {
                _ = try Cobble.parseAsRoot(args)
            }
        }
    }

    private static func extractRecipes(from markdown: String) -> [String] {
        var recipes: [String] = []
        var inFence = false
        for rawLine in markdown.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inFence.toggle()
                continue
            }
            if inFence {
                if isTargetRecipe(trimmed) { recipes.append(trimmed) }
                continue
            }
            for span in inlineCodeSpans(in: rawLine) where isTargetRecipe(span) {
                recipes.append(span)
            }
        }
        return recipes
    }

    private static func isTargetRecipe(_ snippet: String) -> Bool {
        let tokens = shellTokens(snippet)
        guard tokens.count >= 2, tokens[0] == "cobble" else { return false }
        guard ["memos", "transcribe", "speak"].contains(tokens[1]) else { return false }
        if tokens.count == 2 && tokens[1] != "memos" { return false }
        return !tokens.contains("--help") && !tokens.contains("-h")
    }

    private static func inlineCodeSpans(in line: String) -> [String] {
        var spans: [String] = []
        var index = line.startIndex
        while let open = line[index...].firstIndex(of: "`") {
            let start = line.index(after: open)
            guard start < line.endIndex, let close = line[start...].firstIndex(of: "`") else { break }
            spans.append(String(line[start..<close]).trimmingCharacters(in: .whitespaces))
            index = line.index(after: close)
        }
        return spans
    }

    private static func shellTokens(_ command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        for char in command {
            if let activeQuote = quote {
                if char == activeQuote { quote = nil } else { current.append(char) }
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
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}

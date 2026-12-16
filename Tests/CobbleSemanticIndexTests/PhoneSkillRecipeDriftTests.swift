@testable import cobble
import Foundation
import Testing

@Suite("Phone Shipped Skill CLI Recipe Drift Tests")
struct PhoneSkillRecipeDriftTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Every cobble command snippet in skills/phone/SKILL.md parses through Cobble.parseAsRoot with zero errors")
    func phoneSkillCommandsParseCleanly() throws {
        let skillURL = repoRoot.appendingPathComponent("skills/phone/SKILL.md")
        let content = try String(contentsOf: skillURL, encoding: .utf8)
        let snippets = Self.extractCobbleSnippets(from: content)
        #expect(!snippets.isEmpty, "Expected at least one cobble command snippet in skills/phone/SKILL.md")

        for snippet in snippets {
            let args = Self.tokenize(snippet).dropFirst().map(Self.substitutePlaceholder)
            #expect(throws: Never.self, "Failed to parse snippet `\(snippet)` -> \(Array(args))") {
                _ = try Cobble.parseAsRoot(Array(args))
            }
        }
    }

    @Test("Removed phone CLI routes and --view flags fail to parse")
    func removedPhoneRoutesAndViewFlagsFailToParse() {
        let removed: [[String]] = [
            ["calls", "list"],
            ["voicemail", "list"],
            ["phone", "voicemail", "search", "dentist"],
            ["phone", "voicemail", "transcript", "11111111-2222-4333-8444-555555555555"],
            ["phone", "calls", "list", "--view", "full"],
            ["phone", "calls", "get", "CALL-1", "--view", "summary"],
            ["phone", "voicemail", "list", "--view", "full"],
            ["phone", "voicemail", "get", "11111111-2222-4333-8444-555555555555", "--view", "summary"]
        ]
        for args in removed {
            #expect(throws: (any Error).self, "Expected removed route to fail parsing: \(args)") {
                _ = try Cobble.parseAsRoot(args)
            }
        }
    }

    /// Extracts `cobble ...` commands from fenced code blocks and inline backticks in markdown.
    private static func extractCobbleSnippets(from markdown: String) -> [String] {
        var snippets: [String] = []
        var inFence = false
        for rawLine in markdown.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inFence.toggle()
                continue
            }
            if inFence {
                if trimmed.hasPrefix("cobble ") {
                    snippets.append(trimmed)
                }
                continue
            }
            var index = rawLine.startIndex
            while let open = rawLine[index...].firstIndex(of: "`") {
                let afterOpen = rawLine.index(after: open)
                guard let close = rawLine[afterOpen...].firstIndex(of: "`") else { break }
                let span = String(rawLine[afterOpen..<close]).trimmingCharacters(in: .whitespaces)
                if span.hasPrefix("cobble ") {
                    snippets.append(span)
                }
                index = rawLine.index(after: close)
            }
        }
        return snippets
    }

    private static func tokenize(_ command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        for char in command {
            if let activeQuote = quote {
                if char == activeQuote {
                    quote = nil
                } else {
                    current.append(char)
                }
            } else if char == "\"" || char == "'" {
                quote = char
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

    private static func substitutePlaceholder(_ token: String) -> String {
        switch token {
        case "<id>", "<uuid>":
            "11111111-2222-4333-8444-555555555555"
        case "<path>":
            "/tmp/voicemail.amr"
        case "<query>":
            "appointment"
        case "<name|handle>":
            "+14155550101"
        case "<time>":
            "7d"
        case "<nextCursor>":
            "eyJ2IjoxLCJ0cyI6ODE4MjY1NjAwLjAsInBrIjo0Mn0"
        case "1..200":
            "25"
        default:
            if token.contains("|") && !token.hasPrefix("-") {
                String(token.split(separator: "|").first ?? Substring(token))
            } else {
                token
            }
        }
    }
}

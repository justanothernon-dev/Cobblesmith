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

    @Test("Every cobble command snippet in skills/phone/SKILL.md parses into a real CobbleCommand")
    func phoneSkillCommandsParseCleanly() throws {
        let skillURL = repoRoot.appendingPathComponent("skills/phone/SKILL.md")
        let content = try String(contentsOf: skillURL, encoding: .utf8)
        let snippets = Self.extractCobbleSnippets(from: content)
        #expect(!snippets.isEmpty, "Expected at least one cobble command snippet in skills/phone/SKILL.md")

        for snippet in snippets {
            // Strip --help/-h so ArgumentParser validates real subcommands and flags instead of HelpCommand.
            let args = Self.tokenize(snippet)
                .dropFirst()
                .filter { $0 != "--help" && $0 != "-h" }
                .map(Self.substitutePlaceholder)
            let parsed = try Cobble.parseAsRoot(Array(args))
            let typeName = String(describing: type(of: parsed))
            #expect(
                typeName != "HelpCommand",
                "Unexpected HelpCommand for `\(snippet)` -> \(Array(args))"
            )
            let isValidCommand = (parsed is any CobbleCommand)
                || (parsed is PhoneCLI)
                || (parsed is CallsCLI)
                || (parsed is VoicemailCLI)
            #expect(
                isValidCommand,
                "Expected concrete command for `\(snippet)` -> \(Array(args)), got \(typeName)"
            )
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
            ["phone", "voicemail", "get", "11111111-2222-4333-8444-555555555555", "--view", "summary"],
            ["phone", "voicemail", "list", "--wrap-untrusted"],
            ["phone", "voicemail", "list", "--query", "dentist", "--wrap-untrusted"],
            ["phone", "voicemail", "get", "11111111-2222-4333-8444-555555555555", "--wrap-untrusted"]
        ]
        for args in removed {
            #expect(throws: (any Error).self, "Expected removed route to fail parsing: \(args)") {
                _ = try Cobble.parseAsRoot(args)
            }
        }
    }

    /// Extracts `cobble ...` commands from fenced code blocks (``` or ~~~) and inline backticks in markdown.
    private static func extractCobbleSnippets(from markdown: String) -> [String] {
        var snippets: [String] = []
        var activeFence: String?
        for rawLine in markdown.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if let fence = activeFence {
                if trimmed.hasPrefix(fence) {
                    activeFence = nil
                } else if trimmed.hasPrefix("cobble ") {
                    snippets.append(trimmed)
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                activeFence = "```"
                continue
            }
            if trimmed.hasPrefix("~~~") {
                activeFence = "~~~"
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

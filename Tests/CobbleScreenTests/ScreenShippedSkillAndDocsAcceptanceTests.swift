@testable import cobble
import Foundation
import Testing

@Suite("Screen Shipped Skill and documentation")
struct ScreenShippedSkillAndDocsAcceptanceTests {
    @Test("S-09 the Screen skill describes the hosted capture and replay commands")
    func skillExplainsCommandsAndPrivacy() throws {
        let skill = try contents("skills/screen/SKILL.md")
        #expect(skill.contains("name: screen"))
        for required in [
            "screen windows", "screen capture", "screen record", "--no-ocr",
            "--on-screen", "buffer start", "buffer export", "buffer stop", "--stop",
            "screen.excludeApps", "cobble stop-host"
        ] {
            #expect(skill.contains(required), "Missing Screen skill guidance: \(required)")
        }
        for forbidden in ["screen:r", "--include-offscreen", "--extract-document", "--view"] {
            #expect(!skill.contains(forbidden), "Found removed Screen token in SKILL.md: \(forbidden)")
        }
    }

    @Test("CLI recipe drift: every cobble command snippet in skills/screen/SKILL.md parses cleanly")
    func skillRecipesParseCleanly() throws {
        let skill = try contents("skills/screen/SKILL.md")
        let recipes = Self.extractCobbleRecipes(from: skill)
        #expect(recipes.count >= 10, "Expected at least 10 cobble command recipes in skills/screen/SKILL.md")
        for recipe in recipes {
            let tokens = Self.shellTokens(recipe)
            guard tokens.first == "cobble" else { continue }
            let arguments = Array(tokens.dropFirst())
            #expect(throws: Never.self, "Failed to parse SKILL.md recipe: `\(recipe)`") {
                _ = try Cobble.parseAsRoot(arguments)
            }
        }
    }

    @Test("S-09 repository documentation and ADR changelogs include the Screen domain")
    func documentationIncludesScreen() throws {
        let files = [
            ("README.md", "CobbleScreen"),
            ("AGENTS.md", "skills/screen/"),
            ("GLOSSARY.md", "Replay Buffer"),
            ("CHANGELOG.md", "CobbleScreen"),
            ("docs/adr/0001-domain-routes-and-module-layout.md", "CobbleScreen"),
            ("docs/adr/0004-on-demand-permission-host-and-cli-contract.md", "hasActiveBackgroundWork"),
            ("docs/adr/0006-install-and-skill-delivery.md", "skills/screen/")
        ]
        for (file, marker) in files {
            let document = try contents(file)
            #expect(document.contains(marker), "\(file) does not describe \(marker)")
        }
    }

    @Test("S-07 live video capture disables the microphone")
    func backendExplicitlyDisablesMicrophone() throws {
        let text = try contents("Sources/CobbleScreen/ScreenVideoBackend.swift")
        #expect(text.range(of: #"\.captureMicrophone\s*=\s*false\b"#, options: .regularExpression) != nil)
        #expect(text.range(of: #"\.captureMicrophone\s*=\s*true\b"#, options: .regularExpression) == nil)
    }

    private static func extractCobbleRecipes(from markdown: String) -> [String] {
        var recipes: [String] = []
        var inFence = false
        for rawLine in markdown.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                let tag = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                inFence = !inFence && (tag.isEmpty || ["sh", "bash", "shell"].contains(tag))
                continue
            }
            if inFence, line.hasPrefix("cobble ") {
                recipes.append(line)
                continue
            }
            // Also check inline code spans that contain concrete `cobble ...` commands (excluding `<verb>` templates).
            let segments = line.split(separator: "`", omittingEmptySubsequences: false)
            for index in stride(from: 1, to: segments.count, by: 2) {
                let span = String(segments[index]).trimmingCharacters(in: .whitespaces)
                if span.hasPrefix("cobble "), !span.contains("<"), !span.contains("[") {
                    recipes.append(span)
                }
            }
        }
        return recipes
    }

    private static func shellTokens(_ command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        for char in command {
            if let open = quote {
                if char == open { quote = nil } else { current.append(char) }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == "#", current.isEmpty {
                break
            } else if char.isWhitespace {
                if !current.isEmpty { tokens.append(current); current = "" }
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private func contents(_ relative: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }
}

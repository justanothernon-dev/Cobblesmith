import ArgumentParser
import Foundation
import Testing

@testable import cobble

/// Extracts the `cobble ...` recipes a Shipped Skill shows, from inline code spans and fenced blocks.
private enum SkillRecipes {
    static func load(_ skill: String) throws -> [String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("skills/\(skill)/SKILL.md")
        let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\\\n", with: " ")
        var recipes: [String] = []
        var fenced = false
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                fenced.toggle()
            } else if fenced {
                recipes.append(trimmed)
            } else {
                let spans = line.components(separatedBy: "`")
                recipes += stride(from: 1, to: spans.count, by: 2).map { spans[$0] }
            }
        }
        return recipes.filter { $0.hasPrefix("cobble ") }
    }

    /// Splits a recipe the way a shell would for the quoting these skills use.
    static func arguments(_ recipe: String) -> [String] {
        var words: [String] = []
        var word = ""
        var quote: Character?
        var started = false
        for character in recipe {
            if let open = quote {
                if character == open { quote = nil } else { word.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                started = true
            } else if character == "#", !started {
                break
            } else if character == " " {
                if started { words.append(word) }
                word = ""
                started = false
            } else {
                word.append(character)
                started = true
            }
        }
        if started { words.append(word) }
        return Array(words.dropFirst())
    }
}

@Suite("Search and setup Shipped Skill recipes")
struct SearchSetupSkillRecipeTests {
    // Proves every command the search and setup skills show parses to a runnable command, not a help or parent screen.
    @Test("Every cobble recipe parses", arguments: ["search", "cobblesmith-setup"])
    func everyRecipeParses(skill: String) throws {
        let recipes = try SkillRecipes.load(skill)
        #expect(recipes.count >= 5, "Too few recipes extracted from skills/\(skill)/SKILL.md")
        for recipe in recipes {
            let arguments = SkillRecipes.arguments(recipe)
            #expect(!arguments.contains("--help") && !arguments.contains("-h"), "Help bypass: \(recipe)")
            #expect(throws: Never.self, "\(recipe)") {
                let parsed = try Cobble.parseAsRoot(arguments)
                #expect(parsed is any CobbleCommand && !(parsed is Cobble), "Not an executable command: \(recipe)")
            }
        }
    }

    // Proves the search skill only runs its own two commands, so sibling CLI renames cannot break it.
    @Test("Search skill recipes stay within search and classify")
    func searchRecipesStayInTheirDomain() throws {
        for recipe in try SkillRecipes.load("search") {
            #expect(["search", "classify"].contains(SkillRecipes.arguments(recipe).first ?? ""), "\(recipe)")
        }
    }
}

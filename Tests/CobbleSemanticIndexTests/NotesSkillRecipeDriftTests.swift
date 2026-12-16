@testable import cobble
import ArgumentParser
import Foundation
import Testing

/// Keeps `skills/notes/SKILL.md` in step with the `cobble notes` command tree.
@Suite("Notes Shipped Skill recipe drift")
struct NotesSkillRecipeDriftTests {
    private static let skillURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("skills/notes/SKILL.md")

    // Proves every `cobble notes …` recipe in the Shipped Skill parses against the current CLI.
    @Test("Every cobble notes recipe in the Shipped Skill parses")
    func everyRecipeParses() throws {
        let recipes = try Self.recipes()
        #expect(recipes.count >= 20)
        for recipe in recipes {
            #expect(throws: Never.self, "\(recipe.joined(separator: " "))") { _ = try Cobble.parseAsRoot(recipe) }
        }
    }

    // Proves the Shipped Skill shows a recipe for every top-level notes command and nothing retired.
    @Test("The Shipped Skill covers each notes command and no retired one")
    func everyCommandHasARecipe() throws {
        let used = Set(try Self.recipes().map { $0[1] })
        let commands = Set(NotesCLI.configuration.subcommands.compactMap { $0.configuration.commandName })
        #expect(commands == [
            "accounts", "folders", "tags", "list", "get", "create", "update", "append", "move", "trash", "pin",
            "tag", "checklist", "export-pdf", "attachment", "folder", "shortcuts"
        ])
        #expect(used == commands)
        let text = try String(contentsOf: Self.skillURL, encoding: .utf8)
        for retired in [
            "--view", "notes search", "notes unpin", "notes attach ", "tag add", "table create", "link add",
            "attachments inspect", "folder rename"
        ] {
            #expect(!text.contains(retired), "Retired syntax \(retired) is still in the Shipped Skill")
        }
    }

    /// The arguments after `cobble` of each inline or fenced `cobble notes` recipe, skipping `--help` lines.
    private static func recipes() throws -> [[String]] {
        let text = try String(contentsOf: skillURL, encoding: .utf8)
        let spans = text.components(separatedBy: "`").enumerated().filter { $0.offset.isMultiple(of: 2) == false }
            .map(\.element)
        return spans.filter { $0.hasPrefix("cobble notes ") && !$0.contains("--help") }
            .map { Array(shellWords($0).dropFirst()) }
    }

    /// Splits on spaces outside double quotes.
    private static func shellWords(_ line: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quoted = false
        for character in line {
            if character == "\"" {
                quoted.toggle()
            } else if character == " " && !quoted {
                if !current.isEmpty { words.append(current) }
                current = ""
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words
    }
}

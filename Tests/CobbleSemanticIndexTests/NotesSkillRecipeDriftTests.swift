@testable import cobble
import ArgumentParser
import Foundation
import Testing

/// Keeps `skills/notes/SKILL.md` and the README's Notes examples in step with the `cobble notes` command tree.
@Suite("Notes Shipped Skill recipe drift")
struct NotesSkillRecipeDriftTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func text(_ path: String) throws -> String {
        try String(contentsOf: repoRoot.appendingPathComponent(path), encoding: .utf8)
    }

    // Proves every `cobble notes …` recipe in the Shipped Skill, references, and README parses against the CLI.
    @Test("Every cobble notes recipe in the Shipped Skill, references, and README parses", arguments: [
        "skills/notes/SKILL.md", "skills/notes/references/rich-writes.md", "README.md"
    ])
    func everyRecipeParses(_ path: String) throws {
        let recipes = Self.recipes(in: try Self.text(path))
        let minimum = path == "README.md" ? 5 : 10
        #expect(recipes.count >= minimum)
        for recipe in recipes {
            #expect(throws: Never.self, "\(recipe.joined(separator: " "))") { _ = try Cobble.parseAsRoot(recipe) }
        }
    }

    // Proves recipes inside fenced code blocks are read, so a stale fenced recipe fails the parse check.
    @Test("Fenced code block recipes are extracted and checked")
    func fencedRecipesAreExtracted() {
        let sample = "Intro\n\n```bash\ncobble notes list --query \"venue plan\"\ncobble notes search venue\n```\n"
        let recipes = Self.recipes(in: sample)
        #expect(recipes == [["notes", "list", "--query", "venue plan"], ["notes", "search", "venue"]])
        #expect(throws: (any Error).self) { _ = try Cobble.parseAsRoot(recipes[1]) }
    }

    // Proves the Shipped Skill and references cover every notes command and grouped subcommand, and nothing retired.
    @Test("The Shipped Skill covers each notes command and grouped subcommand and no retired one")
    func everyCommandHasARecipe() throws {
        let skill = try Self.text("skills/notes/SKILL.md") + "\n" + Self.text("skills/notes/references/rich-writes.md")
        let recipes = Self.recipes(in: skill)
        let used = Set(recipes.map { Self.commandPath($0) })
        var commands: Set<String> = []
        for command in NotesCLI.configuration.subcommands {
            let name = command._commandName
            let leaves = command.configuration.subcommands
            if leaves.isEmpty { commands.insert(name) }
            for leaf in leaves { commands.insert(name + " " + leaf._commandName) }
        }
        #expect(commands == [
            "accounts", "folders", "tags", "list", "get", "create", "update", "append", "move", "trash", "pin",
            "tag", "checklist", "export-pdf", "attachment inspect", "attachment export", "attachment add",
            "folder create", "folder update", "folder trash", "shortcuts status", "shortcuts install",
            "shortcuts uninstall"
        ])
        #expect(used == commands)
        for retired in [
            "--view", "notes search", "notes unpin", "notes attach ", "tag add", "table create", "link add",
            "attachments inspect", "folder rename"
        ] {
            #expect(!skill.contains(retired), "Retired syntax \(retired) is still in the Shipped Skill")
        }
    }

    /// `attachment add` for a grouped command, else the top-level command name.
    private static func commandPath(_ recipe: [String]) -> String {
        guard recipe.count > 2, ["attachment", "folder", "shortcuts"].contains(recipe[1]) else { return recipe[1] }
        return recipe[1] + " " + recipe[2]
    }

    /// The arguments after `cobble` of each inline-code or fenced-block `cobble notes` recipe, skipping `--help`.
    static func recipes(in text: String) -> [[String]] {
        var candidates: [String] = []
        var inFence = false
        var prose = ""
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inFence.toggle()
            } else if inFence {
                candidates.append(trimmed)
            } else {
                prose += line + "\n"
            }
        }
        candidates += prose.components(separatedBy: "`").enumerated()
            .filter { !$0.offset.isMultiple(of: 2) }.map(\.element)
        return candidates.filter { $0.hasPrefix("cobble notes ") && !$0.contains("--help") }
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
            } else if character == "#", !quoted, current.isEmpty {
                break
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

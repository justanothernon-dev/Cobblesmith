@testable import cobble
import CobbleReminders
import Foundation
import SmithCore
import Testing

/// The `cobble reminders` command tree, its Shipped Skill recipes, and the JSON shapes it prints.
struct RemindersCLISurfaceTests {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    // Proves every `cobble ...` line in the Reminders Shipped Skill and its references parses against the CLI.
    @Test func everyShippedSkillRecipeParses() throws {
        let skill = Self.repoRoot.appendingPathComponent("skills/reminders")
        let references = try FileManager.default.contentsOfDirectory(
            at: skill.appendingPathComponent("references"), includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "md" }
        var recipes: [String] = []
        for url in [skill.appendingPathComponent("SKILL.md")] + references {
            recipes += Self.fencedCommands(try String(contentsOf: url, encoding: .utf8))
        }
        #expect(recipes.count >= 30)
        for recipe in recipes {
            let arguments = try Self.shellWords(recipe)
            #expect(throws: Never.self, Comment(rawValue: recipe)) {
                _ = try Cobble.parseAsRoot(Array(arguments.dropFirst()))
            }
        }
    }

    // Proves the daily catch-up recipe stays the two documented calls.
    @Test func skillKeepsTheTwoCallDailyCatchUp() throws {
        let skill = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("skills/reminders/SKILL.md"), encoding: .utf8
        )
        #expect(skill.contains("cobble reminders list --overdue\ncobble reminders list --window today --created-today"))
    }

    // Proves the top level is exactly the eleven commands, with no read views, --view, or --all left over.
    @Test func topLevelIsElevenCommandsWithoutViewOrAll() throws {
        let names = RemindersCLI.configuration.subcommands.map { $0._commandName }
        #expect(names == [
            "list", "get", "tags", "deleted", "sharees", "create", "update", "move", "reorder", "delete", "sidebar"
        ])
        for removed in [["today"], ["search", "x"], ["lists"], ["restore", "x"], ["complete", "x"], ["export"]] {
            #expect(throws: (any Error).self) { try Cobble.parseAsRoot(["reminders"] + removed) }
        }
        for flags in [["list", "--view", "full"], ["get", "x", "--view", "full"], ["list", "--all"]] {
            #expect(throws: (any Error).self) { try Cobble.parseAsRoot(["reminders"] + flags) }
        }
    }

    // Proves bare `sidebar` and `sidebar --kind` parse to the read, and container verbs to their writes.
    @Test func sidebarDefaultsToTheReadAndRoutesWrites() throws {
        #expect(try Cobble.parseAsRoot(["reminders", "sidebar"]) is RemindersCLI.SidebarRead)
        let kinds = try #require(
            try Cobble.parseAsRoot(["reminders", "sidebar", "--kind", "lists", "--kind", "smart-lists"])
                as? RemindersCLI.SidebarRead
        )
        #expect(kinds.kind == [.lists, .smartLists])
        let write = try Cobble.parseAsRoot(["reminders", "sidebar", "section", "delete", "Morning", "--list", "Studio"])
        #expect(try CommandRoutingPolicy.hostRoute(write).lane(.default).isSerializedWrite == true)
    }

    // Proves --window accepts today, tomorrow, now, <N>d, and <N>h and rejects anything else.
    @Test func windowParsing() throws {
        let valid: [(String, RemindersWindow)] = [
            ("today", .today), ("Tomorrow", .tomorrow), ("now", .now), ("7d", .days(7)), ("14d", .days(14)),
            ("24h", .hours(24))
        ]
        for (raw, expected) in valid { #expect(try RemindersWindow(parsing: raw) == expected) }
        for raw in ["0d", "7", "d", "-1d", "1.5h", "week", "+3d", ""] {
            let error = #expect(throws: SmithError.self) { try RemindersWindow(parsing: raw) }
            #expect(error?.code == "invalid_window" && error?.exitCode == .usageError)
        }
    }

    // Proves a sidebar row encodes as one key naming its kind.
    @Test func sidebarRowsEncodeAsSingleKeyObjects() throws {
        let rows: [ReminderSidebarRow] = [
            .list(.init(id: "L1", title: "Studio")), .group(.init(id: "G1", title: "Work")),
            .smartList(.init(id: "S1", title: "Radar", kind: "custom", smartListType: "custom")),
            .template(.init(id: "T1", title: "Release"))
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let keys = try rows.map { row in
            let object = try JSONSerialization.jsonObject(with: encoder.encode(row)) as? [String: Any]
            return object?.keys.sorted() ?? []
        }
        #expect(keys == [["list"], ["group"], ["smartList"], ["template"]])
        #expect(try rows.map { try JSONDecoder().decode(ReminderSidebarRow.self, from: encoder.encode($0)) } == rows)
    }

    /// Lines starting with `cobble ` inside fenced code blocks.
    static func fencedCommands(_ markdown: String) -> [String] {
        var inFence = false
        var commands: [String] = []
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") {
                inFence.toggle()
            } else if inFence, line.hasPrefix("cobble ") {
                commands.append(String(line))
            }
        }
        return commands
    }

    /// Splits a command line into words the way a POSIX shell does for plain, single-, and double-quoted words.
    static func shellWords(_ line: String) throws -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        var inWord = false
        for character in line {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "'" || character == "\"" {
                (quote, inWord) = (character, true)
            } else if character == " " {
                if inWord { words.append(current) }
                (current, inWord) = ("", false)
            } else {
                current.append(character)
                inWord = true
            }
        }
        guard quote == nil else { throw SmithError(code: "unbalanced_quote", message: line, exitCode: .usageError) }
        if inWord { words.append(current) }
        return words
    }
}

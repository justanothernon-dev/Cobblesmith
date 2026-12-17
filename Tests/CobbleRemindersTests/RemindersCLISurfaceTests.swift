@testable import cobble
import CobbleReminders
import CobbleSemanticIndex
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
            let text = try String(contentsOf: url, encoding: .utf8)
            recipes += Self.fencedCommands(text) + Self.inlineCommands(text)
        }
        #expect(recipes.count >= 35)
        for recipe in recipes {
            let arguments = try Self.shellWords(recipe)
            #expect(throws: Never.self, Comment(rawValue: recipe)) {
                _ = try Cobble.parseAsRoot(Array(arguments.dropFirst()))
            }
        }
    }

    // Proves inline spans are extracted too, with placeholders filled and prose spans ignored.
    @Test func inlineCommandExtraction() {
        let text = "Run `cobble reminders get <id>` or `cobble doctor`; see `list`.\n"
        #expect(Self.inlineCommands(text) == ["cobble reminders get 1A2B3C4D", "cobble doctor"])
    }

    // Proves search hydration reads a Reminder with plain `reminders get ID` (no removed --view flag).
    @Test func searchHydratesRemindersWithoutView() async throws {
        let recorder = ArgumentRecorder()
        let sources = SearchHostSources { arguments in
            await recorder.record(arguments)
            return PermissionHostOneShotResult(
                exitCode: 0, stdout: Data(#"{"results":[{"id":"1A2B3C4D"}]}"#.utf8), stderr: Data()
            )
        }
        let candidate = SemanticHydrationCandidate(
            itemKey: "reminders:default:1A2B3C4D", domain: .reminders, accountScope: "default",
            sourceID: "1A2B3C4D", chunkID: "c1", spanStart: nil, spanEnd: nil, score: 1
        )
        let outcome = try await sources.hydrate(candidate)
        #expect(outcome == .found(.object(["id": .string("1A2B3C4D")])))
        let sent = await recorder.calls
        #expect(sent == [["reminders", "get", "1A2B3C4D"]])
        #expect(try Cobble.parseAsRoot(sent[0]) is RemindersCLI.Get)
    }

    // Proves --early-reminder with --clear early-reminder is a usage error, not a silent clear.
    @Test func earlyReminderAndItsClearConflict() throws {
        let update = try #require(try Cobble.parseAsRoot([
            "reminders", "update", "1A2B3C4D", "--early-reminder", "1d", "--clear", "early-reminder"
        ]) as? RemindersCLI.Update)
        let error = #expect(throws: SmithError.self) { try update.changes(host: nil) }
        #expect(error?.code == "conflicting_flags" && error?.exitCode == .usageError)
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

    /// Inline `cobble ...` code spans, with documented placeholders filled by sample values.
    static func inlineCommands(_ markdown: String) -> [String] {
        let samples = [
            "<command>": "list", "<id>": "1A2B3C4D", "<list>": "Studio", "<UUID>": "1A2B3C4D", "<query>": "invoice"
        ]
        var commands: [String] = []
        for line in markdown.split(separator: "\n") where !line.hasPrefix("cobble ") {
            for (index, span) in line.split(separator: "`", omittingEmptySubsequences: false).enumerated()
            where index % 2 == 1 && span.hasPrefix("cobble ") {
                var command = String(span)
                for (placeholder, value) in samples {
                    command = command.replacingOccurrences(of: placeholder, with: value)
                }
                commands.append(command)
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
            } else if character == "#", !inWord {
                break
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

actor ArgumentRecorder {
    private(set) var calls: [[String]] = []
    func record(_ arguments: [String]) { calls.append(arguments) }
}

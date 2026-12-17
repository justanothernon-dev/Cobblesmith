import ArgumentParser
@testable import cobble
import Foundation
import SmithTestSupport
import Testing

@Suite("Maps five-command surface")
struct MapsCommandSurfaceTests {
    // Proves the five locked commands parse and the retired commands and flags are rejected.
    @Test func lockedCommandsAndRetiredSurface() {
        let accepted = [
            ["search", "coffee", "--near", "place:sample-id", "--radius", "0.5", "--limit", "25"],
            ["get", "place:sample-id"],
            ["directions", "--origin", "Sample Cafe", "--destination", "Sample Park"],
            ["departures", "--station", "Central", "--near", "Sample Park", "--line", "A"],
            ["look-around", "--at", "Sample Park"]
        ]
        for arguments in accepted {
            #expect(throws: Never.self, "\(arguments)") { try Cobble.parseAsRoot(["maps"] + arguments) }
        }
        let route = ["directions", "--origin", "a", "--destination", "b"]
        let station = ["departures", "--station", "a"]
        let image = ["look-around", "--at", "a"]
        let rejected = [
            ["place", "x"], ["geocode", "x"], ["reverse", "1,2"], ["transit", "--origin", "a", "--destination", "b"],
            ["eta", "--origin", "a", "--destination", "b"], ["snapshot", "--center", "a", "--out", "b"],
            ["search", "x", "--category", "cafe"], ["search", "x", "--view", "full"], ["get", "x", "--view", "full"],
            route + ["--view", "full"], route + ["--alternatives"], route + ["--preference", "less-walking"],
            route + ["--modes", "bus"], station + ["--view", "full"],
            image + ["--width", "800"],
            image + ["--height", "600"], image + ["--format", "png"]
        ]
        for arguments in rejected {
            #expect(throws: (any Error).self, "\(arguments)") { try Cobble.parseAsRoot(["maps"] + arguments) }
        }
    }

    // Proves --depart-at and --arrive-by accept ISO-8601 with or without fractional seconds.
    @Test func timestampsAcceptFractionalSeconds() throws {
        let whole = try MapsCLI.timestamp("2027-01-05T09:00:00Z")
        #expect(try MapsCLI.timestamp("2027-01-05T09:00:00.000Z") == whole)
        #expect(try MapsCLI.timestamp("2027-01-05T04:00:00.500-05:00") == whole.addingTimeInterval(0.5))
        #expect(throws: (any Error).self) { try MapsCLI.timestamp("2027-01-05") }
    }

    // Proves help text never advertises coordinate input.
    @Test func helpOmitsCoordinatePairs() {
        for command in ["search", "directions", "departures", "look-around"] {
            let help = Cobble.helpMessage(for: MapsCLI.configuration.subcommands.first {
                $0._commandName == command
            } ?? MapsCLI.self)
            #expect(!help.contains("lat,lon"), "\(command)")
        }
    }

    // Proves every `cobble maps` recipe in the Shipped Skill parses against the real command tree.
    @Test func shippedSkillRecipesParse() throws {
        let url = TestCLI.repoRoot.appendingPathComponent("skills/maps/SKILL.md")
        let recipes = Self.recipes(in: try String(contentsOf: url, encoding: .utf8))
        let verbs = Set(recipes.compactMap { $0.dropFirst().first })
        #expect(verbs == ["search", "get", "directions", "departures", "look-around"])
        for arguments in recipes {
            #expect(!arguments.contains("--help") && !arguments.contains("-h"), "\(arguments)")
            #expect(throws: Never.self, "cobble \(arguments.joined(separator: " "))") {
                try Cobble.parseAsRoot(arguments)
            }
        }
    }

    // Collects the argument lists of inline code spans and fenced lines that start with `cobble maps`.
    private static func recipes(in markdown: String) -> [[String]] {
        var commands: [String] = []
        var fenced = false
        for line in markdown.components(separatedBy: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("```") {
                fenced.toggle()
            } else if fenced {
                commands.append(text)
            } else {
                commands += text.components(separatedBy: "`").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
            }
        }
        return commands.filter { $0.hasPrefix("cobble maps") }.map { Array(words(in: $0).dropFirst()) }
    }

    private static func words(in command: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        for character in command {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == "#", current.isEmpty {
                break
            } else if character == " " {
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

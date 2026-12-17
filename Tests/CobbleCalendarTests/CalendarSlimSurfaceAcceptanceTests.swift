@testable import cobble
import CobbleCalendar
import Foundation
import SmithCore
import SmithIdentity
import SmithTestSupport
import Testing

@Suite("Calendar slim CLI surface")
struct CalendarSlimSurfaceAcceptanceTests {
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current
    private static let now = ISO8601DateFormatter().date(from: "2026-12-01T13:00:00Z") ?? Date()

    // Every `cobble …` command written in the Shipped Skill parses against the real CLI.
    @Test("Shipped Skill recipes parse")
    func shippedSkillRecipesParse() throws {
        let skill = TestCLI.repoRoot.appendingPathComponent("skills/calendar")
        let files = ["SKILL.md", "references/calendar-selection.md"]
        var recipes: [String] = []
        for file in files {
            var fenced = false
            for line in try String(contentsOf: skill.appendingPathComponent(file), encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false) {
                if line.hasPrefix("```") {
                    fenced.toggle()
                } else if fenced {
                    if line.hasPrefix("cobble ") { recipes.append(String(line)) }
                } else {
                    recipes += line.matches(of: #/`(cobble [^`]+)`/#).map { String($0.1) }
                }
            }
        }
        #expect(recipes.count >= 10)
        for recipe in recipes {
            let words = Self.shellWords(recipe)
            #expect(throws: Never.self, "\(recipe)") { _ = try Cobble.parseAsRoot(Array(words.dropFirst())) }
        }
    }

    private static func shellWords(_ line: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        for char in line {
            if let open = quote {
                if char == open { quote = nil } else { current.append(char) }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == "#", current.isEmpty {
                break
            } else if char.isWhitespace {
                if !current.isEmpty { words.append(current); current = "" }
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty { words.append(current) }
        return words
    }

    // Removed subcommands and flags are rejected; offsets that start with a dash still parse.
    @Test("Removed surface is rejected and signed offsets parse")
    func removedSurfaceIsRejected() throws {
        let removed = [
            ["events", "--from", "today", "--to", "today"], ["search", "review"], ["list", "--view", "full"],
            ["list", "--window", "7d"], ["list", "--availability", "free"], ["get", "id", "--view", "full"],
            ["create", "--title", "T", "--start", "a", "--end", "b", "--attendee", "guest@example.invalid"],
            ["create", "--title", "T", "--start", "a", "--end", "b", "--availability", "free"],
            ["update", "id", "--clear-alarms"], ["update", "id", "--clear", "title"]
        ]
        for arguments in removed {
            #expect(throws: (any Error).self, "\(arguments)") { try Cobble.parseAsRoot(["calendar"] + arguments) }
        }
        #expect(throws: Never.self) { try Cobble.parseAsRoot(["calendar", "list", "--from", "-2d", "--to", "-1h"]) }
    }

    // A bare list is today only; a query without bounds spans six months either side of now.
    @Test("Default windows")
    func defaultWindows() throws {
        let service = Self.service()
        #expect(try service.list().results.map(\.title) == ["Today"])
        #expect(try service.list().extras.window == CalendarWindowMeta(
            from: "2026-12-01T00:00:00Z", to: "2026-12-02T00:00:00Z"
        ))
        #expect(try service.list(query: "o").extras.window == CalendarWindowMeta(
            from: "2026-06-01T13:00:00Z", to: "2027-06-01T13:00:00Z"
        ))
    }

    // Day words and day offsets cover whole days; now, hour and minute offsets are exact instants.
    @Test("Relative bounds", arguments: [
        ("tomorrow", "tomorrow", "2026-12-02T00:00:00Z", "2026-12-03T00:00:00Z"),
        ("-1d", "+2d", "2026-11-30T00:00:00Z", "2026-12-04T00:00:00Z"),
        ("now", "+3h", "2026-12-01T13:00:00Z", "2026-12-01T16:00:00Z"),
        ("-2h", "+30m", "2026-12-01T11:00:00Z", "2026-12-01T13:30:00Z")
    ])
    func relativeBounds(lower: String, upper: String, start: String, end: String) throws {
        let window = try Self.service().list(from: lower, to: upper).extras.window
        #expect(window == CalendarWindowMeta(from: start, to: end))
    }

    // --from alone reads that one day, and --to alone reads from today through it.
    @Test("A single bound")
    func singleBound() throws {
        let service = Self.service()
        #expect(try service.list(from: "tomorrow").results.map(\.title) == ["Tomorrow"])
        #expect(try service.list(to: "+1d").results.map(\.title) == ["Today", "Tomorrow"])
    }

    // List items are compact; get returns notes and URL but leaves out the default busy availability.
    @Test("Compact list, full get, no default availability")
    func listAndGetShapes() throws {
        let service = Self.service()
        let listed = try Self.object(service.list())
        let item = try #require((listed["results"] as? [[String: Any]])?.first)
        #expect(Set(item.keys) == ["id", "title", "start", "end", "calendar", "source"])
        #expect(listed["calendarsRead"] == nil)

        let id = try #require(item["id"] as? String)
        let full = try #require((try Self.object(service.get(id: id))["results"] as? [[String: Any]])?.first)
        #expect(full["notes"] as? String == "Agenda")
        #expect(full["url"] as? String == "https://example.com/today")
        #expect(full["availability"] == nil && full["location"] == nil)

        let tomorrow = try #require(try service.list(from: "tomorrow").results.first?.id)
        #expect(try service.get(id: tomorrow).results.first?.availability == "free")
    }

    // Semantic Index sync still receives notes and URL, and its exact command line parses.
    @Test("Index fields")
    func indexFields() throws {
        #expect(throws: Never.self) {
            try Cobble.parseAsRoot([
                "calendar", "list", "--all-calendars", "--all", "--index-fields",
                "--from", "2026-01-01T00:00:00Z", "--to", "2027-01-01T00:00:00Z"
            ])
        }
        let item = try #require(try Self.service().list(options: CalendarReadOptions(indexFields: true)).results.first)
        #expect(item.notes == "Agenda" && item.url == "https://example.com/today")
    }

    // --clear empties each named field, and refuses a value for the same field.
    @Test("Update clears fields")
    func updateClearsFields() throws {
        let service = Self.service()
        let id = try #require(try service.list().results.first?.id)
        let receipt = try #require(try service.update(CalendarUpdateRequest(
            id: id, clear: [.notes, .url]
        )).results.first)
        #expect(receipt.event?.notes == nil && receipt.event?.url == nil)
        #expect(receipt.changes.map(\.field) == ["notes", "url"])
        #expect {
            _ = try service.update(CalendarUpdateRequest(id: id, notes: "New", clear: [.notes]))
        } throws: { ($0 as? SmithError)?.exitCode == .usageError }
    }

    private static func object(_ page: CalendarPage<some Encodable & Sendable>) throws -> [String: Any] {
        let data = try page.renderOutcomePage().stdout
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func service() -> CalendarService {
        func event(_ title: String, day: Double, availability: CalendarAvailability) -> CalendarEventRecord {
            let start = now.addingTimeInterval(day * 86_400 + 3_600)
            return CalendarEventRecord(
                eventIdentifier: title, title: title, startDate: start, endDate: start.addingTimeInterval(1_800),
                calendarId: "cal", calendarTitle: "Projects", source: "Local", location: "",
                notes: "Agenda", url: "https://example.com/today", availability: availability
            )
        }
        return CalendarService(
            store: FixtureCalendarStore(
                calendars: [CalendarInfo(id: "cal", title: "Projects", source: "Local")],
                events: [event("Today", day: 0, availability: .busy), event("Tomorrow", day: 1, availability: .free)]
            ),
            contactResolver: ContactResolver(store: FixtureContactStore()),
            timeZone: utc,
            now: { now }
        )
    }
}

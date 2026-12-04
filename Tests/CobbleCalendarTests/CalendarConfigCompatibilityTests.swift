import CobbleCalendar
import Foundation
import SmithCore
import Testing

@Suite("Calendar Config Compatibility")
struct CalendarConfigCompatibilityTests {
    private static let registry = DomainRegistry(descriptors: [CobbleCalendarDomain.descriptor])

    private func load(_ json: String, in dir: URL, name: String = "config.json") throws -> SmithConfig {
        let url = dir.appendingPathComponent(name)
        try Data(json.utf8).write(to: url)
        return try SmithConfigLoader.load(from: url, registry: Self.registry)
    }

    private func makeDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-cal-compat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("An existing config file with a calendar section loads its rules and default Calendar")
    func existingCalendarSectionLoadsIdentically() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let loaded = try load("""
        {
          "direct": true,
          "calendar": {
            "calendars": [
              {"title": "Work", "source": "Fastmail", "days": ["mon", "tue", "wed", "thu", "fri"]},
              {"title": "Personal"}
            ],
            "defaultCalendar": {"title": "Personal", "source": "iCloud"}
          }
        }
        """, in: dir)

        #expect(loaded.direct)
        #expect(loaded.calendar == CobbleCalendarConfig(
            calendars: [
                CobbleCalendarSelectionRule(title: "Work", source: "Fastmail", days: [.mon, .tue, .wed, .thu, .fri]),
                CobbleCalendarSelectionRule(title: "Personal")
            ],
            defaultCalendar: CobbleCalendarDefaultTarget(title: "Personal", source: "iCloud")
        ))
    }

    @Test("defaultCalendar still accepts a bare title, and a config without a calendar section has none")
    func bareTitleDefaultAndMissingSection() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bare = try load(#"{"calendar": {"defaultCalendar": "Personal"}}"#, in: dir)
        #expect(bare.calendar?.defaultCalendar == CobbleCalendarDefaultTarget(title: "Personal"))
        #expect(bare.calendar?.calendars == nil)

        #expect(try load(#"{"direct": false}"#, in: dir).calendar == nil)
        #expect(try load(#"{"calendar": null}"#, in: dir).calendar == nil)
    }

    @Test("Invalid calendar values still fail closed with the same invalid_config messages")
    func invalidCalendarValuesFailClosed() throws {
        let dir = try makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cases: [(String, String?)] = [
            (#"{"calendar":{"calendars":[]}}"#, "calendar.calendars must be a non-empty list of Calendar rules."),
            (#"{"calendar":{"calendars":[{"title":"   "}]}}"#,
             "calendar.calendars[0].title must be a non-blank Calendar title."),
            (#"{"calendar":{"calendars":[{"title":"Work","source":" "}]}}"#,
             "calendar.calendars[0].source must be a non-blank Calendar Source."),
            (#"{"calendar":{"calendars":[{"title":"Work","days":[]}]}}"#,
             "calendar.calendars[0].days must be a non-empty list of weekdays (mon through sun)."),
            (#"{"calendar":{"defaultCalendar":""}}"#,
             "calendar.defaultCalendar.title must be a non-blank Calendar title."),
            (#"{"calendar":{"defaultCalendar":{"title":"Team","source":""}}}"#,
             "calendar.defaultCalendar.source must be a non-blank Calendar Source."),
            (#"{"calendar":{"calendars":[{"title":"Work","days":["funday"]}]}}"#, nil),
            (#"{"calendar":{"calendars":"Work"}}"#, nil)
        ]
        for (index, (json, message)) in cases.enumerated() {
            let error = #expect(throws: SmithError.self) {
                _ = try load(json, in: dir, name: "bad-\(index).json")
            }
            #expect(error?.code == "invalid_config")
            #expect(error?.exitCode == .usageError)
            if let message { #expect(error?.message == message) }
        }
    }
}

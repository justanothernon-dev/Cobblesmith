import SmithTestSupport
import Foundation
@testable import CobbleCalendar
import SmithCore
import Testing

@Suite("Calendar edge cases")
struct CalendarEdgeCaseTests {
    private static let fixedNow = ISO8601DateFormatter().date(from: "2026-12-01T15:00:00Z") ?? Date()
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .current

    @Test("All-day end normalization converts EventKit inclusive 23:59:59 to exclusive next midnight")
    func allDayEndNormalizationHandlesEventKitInclusiveEnd() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Self.utc
        let start = ISO8601DateFormatter().date(from: "2027-03-14T00:00:00Z") ?? Date()
        let inclusiveEnd = ISO8601DateFormatter().date(from: "2027-03-14T23:59:59Z") ?? Date()
        let exclusiveEnd = ISO8601DateFormatter().date(from: "2027-03-15T00:00:00Z") ?? Date()

        for end in [inclusiveEnd, start, exclusiveEnd] {
            #expect(CalendarCivilDayCodec.exclusiveEnd(fromEventKitEnd: end, start: start, calendar: cal)
                == exclusiveEnd)
        }
        #expect(CalendarCivilDayCodec.exclusiveEnd(fromInclusiveLocalDate: start, calendar: cal) == exclusiveEnd)
        #expect(CalendarCivilDayCodec.eventKitEnd(fromExclusiveEnd: exclusiveEnd) == inclusiveEnd)
    }

    @Test("Empty location and notes normalize to nil on create and update without tripping readback")
    func emptyLocationAndNotesNormalizeToNil() throws {
        let work = CalendarInfo(id: "cal-work", title: "Work", source: "Fastmail", writable: true)
        let existing = CalendarEventRecord(
            eventIdentifier: "evt-clear",
            title: "Standup",
            startDate: ISO8601DateFormatter().date(from: "2026-12-02T10:00:00Z") ?? Date(),
            endDate: ISO8601DateFormatter().date(from: "2026-12-02T10:30:00Z") ?? Date(),
            calendarId: "cal-work",
            calendarTitle: "Work",
            source: "Fastmail",
            location: "Room A",
            notes: "Old notes"
        )
        let store = FixtureCalendarStore(calendars: [work], events: [existing])
        let service = CalendarService(store: store, timeZone: Self.utc, now: { Self.fixedNow })

        let cleared = try service.update(CalendarUpdateRequest(id: "evt-clear", location: "", notes: ""))
        #expect(cleared.results.first?.event?.location == nil)
        #expect(cleared.results.first?.event?.notes == nil)

        let created = try service.create(CalendarCreateRequest(
            title: "Clean Event",
            start: "2026-12-03T10:00:00Z",
            end: "2026-12-03T11:00:00Z",
            calendar: "Work",
            source: "Fastmail",
            location: "",
            notes: ""
        ))
        #expect(created.results.first?.event?.location == nil)
        #expect(created.results.first?.event?.notes == nil)
    }

    @Test("Empty calendar.calendars array in config fails with invalid_config instead of a quiet empty day")
    func emptyConfiguredCalendarsArrayIsRejected() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-empty-cal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("config.json")
        try Data(#"{"calendar":{"calendars":[]}}"#.utf8).write(to: url)
        do {
            _ = try SmithConfigLoader.load(
                from: url, registry: DomainRegistry(descriptors: [CobbleCalendarDomain.descriptor])
            )
            Issue.record("Expected invalid_config for empty calendar.calendars")
        } catch let error as SmithError {
            #expect(error.code == "invalid_config")
            #expect(error.exitCode == .usageError)
        }
    }

    @Test("PermissionHostOneShotResult preserves retrySafe false for uncertain/unverified write errors")
    func unverifiedWriteErrorPreservesRetrySafeFalse() throws {
        let error = SmithError(
            code: "calendar_write_unverified",
            message: "Could not verify write.",
            exitCode: .runtimeOrUncertainFailure,
            retrySafe: false
        )
        let rendered = PermissionHostOneShotResult(error: error)
        let obj = try JSONSerialization.jsonObject(with: rendered.stdout) as? [String: Any]
        let payload = obj?["error"] as? [String: Any]
        #expect(payload?["retrySafe"] as? Bool == false)
    }
}

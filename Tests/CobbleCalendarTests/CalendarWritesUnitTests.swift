import SmithTestSupport
import Foundation
import CobbleCalendar
import SmithCore
import Testing

@Suite("Calendar write validation and verification")
struct CalendarWritesUnitTests {
    private let writable = CalendarInfo(id: "local", title: "Planning", source: "Local")
    private let start = "2027-03-14T06:00:00Z"
    private let end = "2027-03-14T07:00:00Z"

    private func service(_ store: any CalendarStore) throws -> CalendarService {
        CalendarService(
            store: store,
            config: CobbleCalendarConfig(defaultCalendar: CobbleCalendarDefaultTarget(title: writable.title)),
            timeZone: try #require(TimeZone(identifier: "America/New_York"))
        )
    }

    @Test("An inclusive all-day date spans the local day across daylight saving time")
    func inclusiveEnd() throws {
        let store = FixtureCalendarStore(calendars: [writable])
        let service = try service(store)
        let receipt = try #require(service.create(.init(
            title: "Planning", start: "2027-03-14", end: "2027-03-14", allDay: true
        )).results.first)
        let saved = try #require(store.allEvents.first)
        #expect(saved.endDate.timeIntervalSince(saved.startDate) == 23 * 3600)
        #expect(receipt.startWeekday == "Sunday")
        #expect(receipt.endWeekday == "Sunday")
        let preview = try service.update(.init(id: saved.eventIdentifier, notes: "Revised", dryRun: true))
        #expect(preview.results.first?.changes.map(\.field) == ["notes"])
        #expect(store.mutations.count == 1)
    }

    @Test("Invalid or mismatched dates are rejected before mutation")
    func invalidDates() throws {
        let store = FixtureCalendarStore(calendars: [writable])
        let service = try service(store)
        for (lower, upper, allDay) in [
            ("Tuesday", end, false), ("2027-03-14", end, false), (start, start, false), (end, start, false),
            (start, end, true), ("2027-03-15", "2027-03-14", true), ("2027-02-30", "2027-03-01", true)
        ] {
            expectError("usage_error") {
                _ = try service.create(.init(title: "Planning", start: lower, end: upper, allDay: allDay))
            }
        }
        #expect(store.mutations.isEmpty)
    }

    @Test("Alarms accept relative durations and reject malformed or overflowing input")
    func alarms() throws {
        let store = FixtureCalendarStore(calendars: [writable])
        let service = try service(store)
        for value in ["", "1", "--1m", "1.5h", "15min", "999999999999999999h"] {
            expectError("usage_error") {
                _ = try service.create(.init(title: "Planning", start: start, end: end, alarms: [value]))
            }
        }
        #expect(store.mutations.isEmpty)
        let saved = try service.create(.init(
            title: "Planning", start: start, end: end, alarms: ["0m", "-15m", "1h", "1d"]
        ))
        #expect(saved.results.first?.event?.alarms?.map(\.relativeOffsetSeconds) == [0, -900, -3600, -86400])
    }

    @Test("Recurrence requires a frequency and a single valid end condition")
    func recurrence() throws {
        let store = FixtureCalendarStore(calendars: [writable])
        let service = try service(store)
        typealias Bounds = (until: String?, count: Int?)
        let invalid: [(CalendarRecurrenceFrequency?, Bounds)] = [
            (nil, (nil, 2)), (nil, ("2027-03-16", nil)), (.daily, ("2027-03-16", 2)),
            (.daily, (nil, 0)), (.daily, ("Monday", nil)), (.daily, (start, nil)), (.daily, ("2027-03-13", nil))
        ]
        for (frequency, bounds) in invalid {
            expectError("usage_error") {
                _ = try service.create(.init(
                    title: "Planning", start: start, end: end, repeatFrequency: frequency,
                    repeatUntil: bounds.until, repeatCount: bounds.count
                ))
            }
        }
        #expect(store.mutations.isEmpty)
        let output = try service.create(.init(
            title: "Planning", start: start, end: end, repeatFrequency: .daily, repeatUntil: "2027-03-15"
        ))
        #expect(output.results.first?.event?.recurrence?.endDate == "2027-03-16T03:59:59Z")
    }

    @Test("Missing permission blocks every write including previews")
    func passivePermission() throws {
        let store = FixtureCalendarStore(status: .denied, calendars: [writable])
        let service = try service(store)
        let writes: [() throws -> CalendarWriteOutput] = [
            { try service.create(.init(title: "Planning", start: start, end: end, dryRun: true)) },
            { try service.update(.init(id: "missing", title: "Revision")) },
            { try service.delete(.init(id: "missing")) }
        ]
        for write in writes {
            do {
                _ = try write()
                Issue.record("Expected permission refusal")
            } catch let error as SmithError {
                #expect(error.code == "calendars_permission_required")
                #expect(error.exitCode == .permissionOrGuardBlocked)
                #expect(error.missingPermission == "calendars")
                #expect(error.remediation?.contains("cobble authorize") == true)
            }
        }
        #expect(store.mutations.isEmpty)
    }

    @Test("Create refuses attendee writes, missing Calendars and read-only destinations")
    func createRefusals() throws {
        let store = FixtureCalendarStore(calendars: [
            CalendarInfo(id: writable.id, title: writable.title, source: writable.source, writable: false)
        ])
        let service = try service(store)
        expectError("unsupported_public_eventkit") {
            _ = try service.create(.init(
                title: "Planning", start: start, end: end, attendees: ["guest@example.invalid"]
            ))
        }
        expectError("calendar_not_found") {
            _ = try service.create(.init(title: "Planning", start: start, end: end, calendar: "Absent", dryRun: true))
        }
        expectError("calendar_read_only") {
            _ = try service.create(.init(title: "Planning", start: start, end: end))
        }
        #expect(store.mutations.isEmpty)
    }

    @Test("Delete refuses a read-only Calendar")
    func readOnlyDelete() throws {
        let store = FixtureCalendarStore(calendars: [
            CalendarInfo(id: writable.id, title: writable.title, source: writable.source, writable: false)
        ], events: [CalendarEventRecord(
            eventIdentifier: "event", title: "Planning", startDate: Date(timeIntervalSince1970: 0),
            endDate: Date(timeIntervalSince1970: 3600), calendarId: writable.id, calendarTitle: writable.title,
            source: writable.source
        )])
        let service = try service(store)
        expectError("calendar_read_only") { _ = try service.delete(.init(id: "event")) }
        #expect(store.mutations.isEmpty)
    }

    @Test("An unchanged recurring Event keeps its series without a save")
    func noChange() throws {
        let store = FixtureCalendarStore(calendars: [writable])
        let service = try service(store)
        let created = try #require(service.create(.init(
            title: "Planning", start: start, end: end, repeatFrequency: .weekly
        )).results.first?.event)
        let update = try service.update(.init(id: created.id, span: .future, title: created.title))
        let receipt = try #require(update.results.first)
        #expect(receipt.changes.isEmpty)
        #expect(receipt.event == created)
        #expect(store.mutations.count == 1)
    }

    private func expectError(_ code: String, _ operation: () throws -> Void) {
        #expect { try operation() } throws: { ($0 as? SmithError)?.code == code }
    }
}

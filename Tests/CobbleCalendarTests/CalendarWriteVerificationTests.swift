import SmithTestSupport
import Foundation
import CobbleCalendar
import SmithCore
import Testing

@Suite("Calendar write receipts")
struct CalendarWriteVerificationTests {
    @Test("A stale update, surviving delete, or failed read cannot produce a success receipt")
    func failedVerification() throws {
        for fault in VerificationStore.Fault.allCases {
            let store = VerificationStore(fault: fault)
            let service = CalendarService(store: store)
            #expect {
                if fault == .staleUpdate || fault == .missingUpdate {
                    _ = try service.update(.init(id: "event", title: "Revised"))
                } else {
                    _ = try service.delete(.init(id: "event"))
                }
            } throws: { error in
                guard let error = error as? SmithError else { return false }
                return error.code == "calendar_write_unverified" && error.exitCode == .runtimeOrUncertainFailure
                    && !error.retrySafe
            }
            #expect(store.fixture.mutations.count == 1)
        }
    }

    @Test("A moved detached Occurrence keeps its original address")
    func movedOccurrence() throws {
        let origin = Date(timeIntervalSince1970: 1_800_000_000)
        let calendar = CalendarInfo(id: "studio", title: "Studio", source: "Local")
        let event = CalendarEventRecord(
            eventIdentifier: "weekly", title: "Planning", startDate: origin, endDate: origin.addingTimeInterval(3600),
            occurrenceDate: origin, calendarId: calendar.id, calendarTitle: calendar.title, source: calendar.source,
            isRecurring: true, recurrence: CalendarRecurrence(frequency: .weekly)
        )
        let service = CalendarService(store: FixtureCalendarStore(calendars: [calendar], events: [event]))
        let original = try #require(service.events(from: "2027-01-13", to: "2027-01-18").results.first)
        let moved = try #require(service.update(.init(
            id: original.id, start: "2027-01-19T01:00:00Z", end: "2027-01-19T02:00:00Z"
        )).results.first?.event)
        #expect(try service.get(id: original.id).results.first == moved)
        #expect(try service.delete(.init(id: moved.id)).results.first?.deleted == true)
    }

    @Test("Sources with the same display name remain distinct in a dry-run")
    func sameSourceTitles() throws {
        let first = CalendarInfo(id: "one", title: "Studio", source: "Account", sourceIdentifier: "one-source")
        let second = CalendarInfo(id: "two", title: "Design", source: "Account", sourceIdentifier: "two-source")
        let store = FixtureCalendarStore(calendars: [first, second], events: [VerificationStore.event(on: first)])
        let service = CalendarService(store: store)
        #expect {
            _ = try service.update(.init(id: "event", calendar: second.title, dryRun: true))
        } throws: { ($0 as? SmithError)?.code == "cross_source_move_unsupported" }
        #expect(store.mutations.isEmpty)
    }
}

private struct VerificationStore: CalendarStore {
    enum Fault: CaseIterable {
        case staleUpdate, missingUpdate, survivingDelete, failedDeleteRead
    }

    let fault: Fault
    let fixture: FixtureCalendarStore
    let original: CalendarEventRecord

    static func event(on calendar: CalendarInfo) -> CalendarEventRecord {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        return CalendarEventRecord(
            eventIdentifier: "event", title: "Planning", startDate: start, endDate: start.addingTimeInterval(3600),
            calendarId: calendar.id, calendarTitle: calendar.title, source: calendar.source
        )
    }

    init(fault: Fault) {
        self.fault = fault
        let calendar = CalendarInfo(id: "studio", title: "Studio", source: "Local")
        original = Self.event(on: calendar)
        fixture = FixtureCalendarStore(calendars: [calendar], events: [original])
    }

    func authorizationStatus() -> CalendarsAccessStatus { .granted }
    func fetchCalendars() throws -> [CalendarInfo] { try fixture.fetchCalendars() }
    func fetchEvents(from start: Date, to end: Date, calendarIDs: [String]) throws -> [CalendarEventRecord] {
        try fixture.fetchEvents(from: start, to: end, calendarIDs: calendarIDs)
    }

    func fetchEventCandidates(eventIdentifier: String, occurrenceDate: Date?) throws -> [CalendarEventRecord] {
        if fixture.mutations.isEmpty {
            return try fixture.fetchEventCandidates(eventIdentifier: eventIdentifier, occurrenceDate: occurrenceDate)
        }
        switch fault {
        case .staleUpdate, .survivingDelete: return [original]
        case .missingUpdate: return []
        case .failedDeleteRead: throw SmithError(code: "calendar_read_failed", message: "Fixture read failed.")
        }
    }

    func createEvent(_ input: CalendarStoreCreateInput) throws -> CalendarEventRecord {
        try fixture.createEvent(input)
    }

    func updateEvent(_ input: CalendarStoreUpdateInput) throws -> CalendarEventRecord {
        try fixture.updateEvent(input)
    }

    func deleteEvent(_ target: CalendarEventRecord, span: CalendarSpan) throws {
        try fixture.deleteEvent(target, span: span)
    }
}

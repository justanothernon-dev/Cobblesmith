import SmithTestSupport
import Foundation
@testable import CobbleCalendar
import SmithCore
import Testing

@Suite("Calendar write receipts")
struct CalendarWriteVerificationTests {
    @Test("A stale update, surviving delete, or failed read cannot produce a success receipt")
    func failedVerification() throws {
        for fault in VerificationStore.Fault.allCases where fault != .wrongInterval {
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

    @Test("Sources with the same display name remain distinct")
    func sameSourceTitles() throws {
        let first = CalendarInfo(id: "one", title: "Studio", source: "Account", sourceIdentifier: "one-source")
        let second = CalendarInfo(id: "two", title: "Design", source: "Account", sourceIdentifier: "two-source")
        let store = FixtureCalendarStore(calendars: [first, second], events: [VerificationStore.event(on: first)])
        let service = CalendarService(store: store)
        #expect {
            _ = try service.update(.init(id: "event", calendar: second.title))
        } throws: { ($0 as? SmithError)?.code == "cross_source_move_unsupported" }
        #expect(store.mutations.isEmpty)
    }

    @Test("An RSVP is not a concurrent edit, while any other field change is")
    func staleSnapshotIgnoresParticipants() {
        let calendar = CalendarInfo(id: "studio", title: "Studio", source: "Local")
        let original = VerificationStore.event(on: calendar)
        var answered = original
        answered.attendees = [CalendarParticipant(email: "sam@example.test", status: "accepted")]
        answered.organizer = CalendarParticipant(email: "alex@example.test")
        #expect(answered.isSameSnapshot(as: original))

        let edits: [(inout CalendarEventRecord) -> Void] = [
            { $0.title = "Moved" }, { $0.calendarTitle = "Renamed" }, { $0.source = "Other" },
            { $0.endDate += 60 }, { $0.notes = "New" }
        ]
        for edit in edits {
            var changed = answered
            edit(&changed)
            #expect(!changed.isSameSnapshot(as: original))
        }
        let recurring = CalendarEventRecord(
            eventIdentifier: original.eventIdentifier, title: original.title, startDate: original.startDate,
            endDate: original.endDate, calendarId: original.calendarId, calendarTitle: original.calendarTitle,
            source: original.source, isRecurring: true
        )
        #expect(!recurring.isSameSnapshot(as: original))
    }

    @Test("Create is unverified when the persisted recurrence interval differs")
    func recurrenceIntervalMismatch() throws {
        let store = VerificationStore(fault: .wrongInterval)
        let service = CalendarService(store: store)
        #expect {
            _ = try service.create(.init(
                title: "Planning", start: "2027-03-14T06:00:00Z", end: "2027-03-14T07:00:00Z",
                calendar: "Studio", repeatFrequency: .weekly
            ))
        } throws: { ($0 as? SmithError)?.code == "calendar_write_unverified" }
        #expect(store.fixture.mutations.count == 1)
    }
}

private struct VerificationStore: CalendarStore {
    enum Fault: CaseIterable {
        case staleUpdate, missingUpdate, survivingDelete, failedDeleteRead, wrongInterval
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
        case .wrongInterval:
            return try fixture.fetchEventCandidates(eventIdentifier: eventIdentifier, occurrenceDate: occurrenceDate)
                .map(Self.everyOtherWeek)
        }
    }

    private static func everyOtherWeek(_ event: CalendarEventRecord) -> CalendarEventRecord {
        CalendarEventRecord(
            eventIdentifier: event.eventIdentifier, externalIdentifier: event.externalIdentifier, title: event.title,
            startDate: event.startDate, endDate: event.endDate, occurrenceDate: event.occurrenceDate,
            calendarId: event.calendarId, calendarTitle: event.calendarTitle, source: event.source,
            isRecurring: event.isRecurring, recurrence: CalendarRecurrence(frequency: .weekly, interval: 2)
        )
    }

    func apply(_ plan: CalendarMutationPlan) throws -> CalendarEventRecord {
        try fixture.apply(plan)
    }

    func deleteEvent(_ target: CalendarEventRecord, span: CalendarSpan) throws {
        try fixture.deleteEvent(target, span: span)
    }
}

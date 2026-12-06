import SmithTestSupport
import Foundation
import CobbleCalendar
import SmithCore
import SmithIdentity
import Testing

struct CalendarParticipantLookupTests {
    private let contacts = FixtureContactStore(cards: [
        ContactCard(id: "one", displayName: "One", emailHandles: ["guest@example.invalid", "shared@example.invalid"]),
        ContactCard(id: "two", displayName: "Two", emailHandles: ["shared@example.invalid"])
    ])

    private func service() -> CalendarService {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let event = CalendarEventRecord(
            eventIdentifier: "meeting", title: "Meeting", startDate: start, endDate: start.addingTimeInterval(600),
            calendarId: "cal", calendarTitle: "Work", source: "Fixture",
            organizer: CalendarParticipant(name: "Chair", email: "host@example.invalid"),
            attendees: [
                CalendarParticipant(name: "Visitor", email: "guest@example.invalid"),
                CalendarParticipant(email: "shared@example.invalid"),
                CalendarParticipant(email: "absent@example.invalid")
            ]
        )
        return CalendarService(
            store: FixtureCalendarStore(calendars: [CalendarInfo(id: "cal", title: "Work", source: "Fixture")],
                                        events: [event]),
            contactResolver: ContactResolver(store: contacts), now: { start }
        )
    }

    @Test(arguments: ["CHAIR", "HOST@", "VISITOR", "GUEST@"])
    func searchParticipant(_ query: String) throws {
        #expect(try service().search(query: query).results.map(\.title) == ["Meeting"])
        #expect(try service().search(query: "unrelated").results.isEmpty)
    }

    @Test func getResolvesOnlyUniqueEmailsWithoutEnumeration() throws {
        let service = service()
        let id = try #require(service.search(query: "Meeting").results.first?.id)
        let detail = try #require(service.get(id: id).results.first)
        #expect((detail.attendees ?? []).map(\.contactId) == ["one", nil, nil])
        #expect(contacts.enumerateCallCount == 0)
    }
}

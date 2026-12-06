import SmithTestSupport
import EventKit
import Foundation
import CobbleCalendar
import SmithCore
import SmithIdentity
import Testing

@Suite("Warm Calendar Cache Acceptance")
struct WarmCalendarCacheAcceptanceTests {
    @Test("LiveEventKitCalendarStore resets cached state on EKEventStoreChanged notifications and explicit invalidate")
    func eventStoreChangedAndInvalidateResetStore() {
        let center = NotificationCenter()
        let store = LiveEventKitCalendarStore(notificationCenter: center)
        #expect(store.storeResetCount == 0)

        center.post(name: .EKEventStoreChanged, object: nil)
        #expect(store.storeResetCount == 1)

        store.invalidate()
        #expect(store.storeResetCount == 2)
    }

    @Test("CalendarService reuses an already-warm ContactResolver without extra Contacts enumerations")
    func calendarReusesWarmSharedContactResolver() throws {
        let contacts = FixtureContactStore(status: .granted, cards: [
            ContactCard(
                id: "contact-a",
                displayName: "Alex Guest",
                labeledEmails: [ContactLabeledEmail(label: "work", value: "guest@example.invalid")]
            )
        ])
        let resolver = ContactResolver(store: contacts)
        _ = try resolver.allCards()
        #expect(contacts.enumerateCallCount == 1)

        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let event = CalendarEventRecord(
            eventIdentifier: "evt-1",
            title: "Design Sync",
            startDate: start,
            endDate: start.addingTimeInterval(1800),
            calendarId: "cal-1",
            calendarTitle: "Work",
            source: "Fixture",
            attendees: [CalendarParticipant(name: "Alex", email: "guest@example.invalid")]
        )
        let calStore = FixtureCalendarStore(
            calendars: [CalendarInfo(id: "cal-1", title: "Work", source: "Fixture")],
            events: [event]
        )
        let service = CalendarService(store: calStore, contactResolver: resolver, now: { start })
        let id = try #require(service.search(query: "Design Sync").results.first?.id)
        let detail = try #require(service.get(id: id).results.first)

        #expect(detail.attendees?.first?.contactId == "contact-a")
        #expect(contacts.enumerateCallCount == 1)
        #expect(contacts.targetedEmailLookups.isEmpty)
    }
}

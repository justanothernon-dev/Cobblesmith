import SmithTestSupport
import EventKit
import Foundation
@testable import CobbleCalendar
import SmithCore
import SmithIdentity
import Synchronization
import Testing

@Suite("Warm Calendar Cache Acceptance")
struct WarmCalendarCacheAcceptanceTests {
    @Test("One EventKit store is reused and reset only on the next use after a change or invalidate")
    func eventStoreChangedDefersResetToNextUse() {
        let center = NotificationCenter()
        let eventStore = CountingEventStore()
        let store = LiveEventKitCalendarStore(notificationCenter: center, makeEventStore: { eventStore })
        func use() -> ObjectIdentifier { store.withEventStore { ObjectIdentifier($0) } }

        let first = use()
        #expect(eventStore.resetCount == 0)

        center.post(name: .EKEventStoreChanged, object: nil)
        #expect(eventStore.resetCount == 0)
        eventStore.publishUpdatedTitle("Updated Standup")
        #expect(use() == first)
        #expect(eventStore.resetCount == 1)
        #expect(store.withEventStore { ($0 as? CountingEventStore)?.visibleTitle } == "Updated Standup")
        _ = use()
        #expect(eventStore.resetCount == 1)

        store.invalidate()
        _ = use()
        #expect(eventStore.resetCount == 2)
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

private final class CountingEventStore: EKEventStore, @unchecked Sendable {
    private let resets = Mutex(0)
    private let cachedTitle = Mutex("Initial Standup")
    private let backingTitle = Mutex("Initial Standup")

    var resetCount: Int { resets.withLock { $0 } }
    var visibleTitle: String { cachedTitle.withLock { $0 } }

    func publishUpdatedTitle(_ title: String) {
        backingTitle.withLock { $0 = title }
    }

    override func reset() {
        resets.withLock { $0 += 1 }
        let latest = backingTitle.withLock { $0 }
        cachedTitle.withLock { $0 = latest }
        super.reset()
    }
}

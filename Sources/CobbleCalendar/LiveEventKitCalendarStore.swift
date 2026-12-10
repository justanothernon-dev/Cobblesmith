import EventKit
import Foundation
import SmithCore
import Synchronization

/// Lock-confined store cache that defers `reset` until the next access after an invalidation or change notification.
final class EventStoreCache<Store: AnyObject>: @unchecked Sendable {
    private let operations = Mutex<Store?>(nil)
    // EventKit can publish a change during an operation, so the observer only raises this flag.
    private let needsReset = Mutex(false)
    private let notificationCenter: NotificationCenter
    private let makeStore: @Sendable () -> Store
    private let resetStore: @Sendable (Store) -> Void
    nonisolated(unsafe) private var changeObserver: (any NSObjectProtocol)?

    init(
        notificationCenter: NotificationCenter,
        makeStore: @escaping @Sendable () -> Store,
        resetStore: @escaping @Sendable (Store) -> Void
    ) {
        self.notificationCenter = notificationCenter
        self.makeStore = makeStore
        self.resetStore = resetStore
        changeObserver = notificationCenter.addObserver(
            forName: .EKEventStoreChanged, object: nil, queue: nil
        ) { [weak self] _ in
            self?.invalidate()
        }
    }

    deinit {
        if let changeObserver { notificationCenter.removeObserver(changeObserver) }
    }

    func invalidate() {
        needsReset.withLock { $0 = true }
    }

    func withStore<Value: Sendable>(_ operation: (Store) throws -> Value) rethrows -> Value {
        try operations.withLock { slot in
            let store = slot ?? makeStore()
            slot = store
            let stale = needsReset.withLock { flag in
                defer { flag = false }
                return flag
            }
            if stale { resetStore(store) }
            return try operation(store)
        }
    }
}

/// Live Apple EventKit store adapter.
public final class LiveEventKitCalendarStore: CalendarStore {
    private let storeCache: EventStoreCache<EKEventStore>
    let civilCalendar: Calendar

    public init(
        notificationCenter: NotificationCenter = .default,
        timeZone: TimeZone = .current
    ) {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        self.civilCalendar = gregorian
        self.storeCache = EventStoreCache(
            notificationCenter: notificationCenter,
            makeStore: { EKEventStore() },
            resetStore: { $0.reset() }
        )
    }

    /// Marks the cached EventKit objects stale, so the next read or write discards them first.
    public func invalidate() {
        storeCache.invalidate()
    }

    /// Runs `operation` on the confined store, first discarding cached objects if EventKit reported a change.
    func withEventStore<Value: Sendable>(_ operation: (EKEventStore) throws -> Value) rethrows -> Value {
        try storeCache.withStore(operation)
    }

    public func authorizationStatus() -> CalendarsAccessStatus {
        CobbleCalendarDomain.authorizationStatus()
    }

    public func fetchCalendars() throws -> [CalendarInfo] {
        try read { store in
            let defaultId = store.defaultCalendarForNewEvents?.calendarIdentifier
            return try store.calendars(for: .event).map { calendar in
                guard let source = calendar.source else {
                    throw SmithError(
                        code: "calendar_read_failed",
                        message: "EventKit returned a Calendar without a Calendar Source.",
                        exitCode: .runtimeOrUncertainFailure
                    )
                }
                return CalendarInfo(
                    id: calendar.calendarIdentifier, title: calendar.title, source: source.title,
                    writable: calendar.allowsContentModifications, type: calendarType(calendar),
                    colorHex: colorHex(calendar.cgColor), isDefault: calendar.calendarIdentifier == defaultId,
                    sourceIdentifier: source.sourceIdentifier
                )
            }
        }
    }

    public func fetchEvents(
        from startDate: Date,
        to endDate: Date,
        calendarIDs: [String]
    ) throws -> [CalendarEventRecord] {
        guard !calendarIDs.isEmpty else { return [] }
        return try read { store in
            let calendars = try calendarIDs.map { id in
                guard let calendar = store.calendar(withIdentifier: id), calendar.allowedEntityTypes.contains(.event)
                else {
                    throw SmithError(
                        code: "calendar_read_failed",
                        message: "Calendar \(id) became unavailable while reading Events.",
                        exitCode: .runtimeOrUncertainFailure
                    )
                }
                return calendar
            }
            return try events(in: store, from: startDate, to: endDate, calendars: calendars).map {
                try eventRecord($0, includeDetails: false, calendar: civilCalendar)
            }
        }
    }

    public func fetchEventCandidates(eventIdentifier: String, occurrenceDate: Date?) throws -> [CalendarEventRecord] {
        try read { store in
            try eventCandidates(in: store, identifier: eventIdentifier, date: occurrenceDate).map {
                try eventRecord($0, includeDetails: true, calendar: civilCalendar)
            }
        }
    }

    func eventCandidates(in store: EKEventStore, identifier eventIdentifier: String, date occurrenceDate: Date?)
        -> [EKEvent] {
        let event = store.event(withIdentifier: eventIdentifier)
        guard let occurrenceDate else {
            if let event { return [event] }
            let matches = store.calendarItems(withExternalIdentifier: eventIdentifier).compactMap { $0 as? EKEvent }
            return matches
        }

        var candidates = event.map { [$0] } ?? []
        let calendar = event?.calendar
        let externalId = event?.calendarItemExternalIdentifier
        if let calendar, let externalId {
            // A detached Occurrence may have a separate local identifier. External IDs are scoped to this Calendar.
            let related = store.calendarItems(withExternalIdentifier: externalId).compactMap { $0 as? EKEvent }
            candidates += related.filter { $0.calendar?.calendarIdentifier == calendar.calendarIdentifier }
        }

        let predicate = store.predicateForEvents(
            withStart: occurrenceDate.addingTimeInterval(-86_400),
            end: occurrenceDate.addingTimeInterval(86_400),
            calendars: calendar.map { [$0] }
        )
        candidates += store.events(matching: predicate).filter {
            $0.eventIdentifier == eventIdentifier
                || (externalId != nil && $0.calendarItemExternalIdentifier == externalId)
        }
        return candidates
    }

    private func read<Value: Sendable>(_ operation: (EKEventStore) throws -> Value) throws -> Value {
        try authorizationStatus().requireFullAccess()
        return try withEventStore { eventStore in
            do {
                let value = try operation(eventStore)
                // EventKit's synchronous reads can return empty collections when access changes.
                try authorizationStatus().requireFullAccess()
                return value
            } catch {
                try authorizationStatus().requireFullAccess()
                throw error
            }
        }
    }

    private func events(
        in store: EKEventStore, from start: Date, to end: Date, calendars: [EKCalendar]
    ) -> [EKEvent] {
        var events: [EKEvent] = []
        var lower = start
        let calendar = Calendar(identifier: .gregorian)
        while lower < end {
            // EventKit silently truncates predicates longer than four years.
            let fourYears = calendar.date(byAdding: .year, value: 4, to: lower) ?? end
            let upper = end <= fourYears ? end : calendar.date(byAdding: .year, value: 3, to: lower) ?? end
            let predicate = store.predicateForEvents(withStart: lower, end: upper, calendars: calendars)
            events += store.events(matching: predicate)
            lower = upper
        }
        return events
    }

    /// Resets the store after every write so read-back cannot see unsaved or cached EKObjects.
    func write<Value: Sendable>(_ operation: (EKEventStore) throws -> Value) throws -> Value {
        try authorizationStatus().requireFullAccess()
        return try withEventStore { store in
            defer { store.reset() }
            do {
                return try operation(store)
            } catch let error as SmithError {
                throw error
            } catch let error as NSError {
                try authorizationStatus().requireFullAccess()
                throw calendarWriteError(error)
            }
        }
    }
}

import EventKit
import Foundation
import GrannyCore
import Synchronization

/// Live Apple EventKit store adapter.
public final class LiveEventKitCalendarStore: CalendarStore {
    // EventKit objects are only used while holding the operations lock.
    private struct CachedStore: @unchecked Sendable {
        let value: EKEventStore
    }

    private struct Cache {
        var store: CachedStore?
        var resetCount = 0
    }

    // EventKit can publish a change during an operation. The observer only needs the cache lock.
    private let operations = Mutex(())
    private let cache = Mutex(Cache())
    private let notificationCenter: NotificationCenter
    nonisolated(unsafe) private var changeObserver: (any NSObjectProtocol)?

    public init(notificationCenter: NotificationCenter = .default) {
        self.notificationCenter = notificationCenter
        changeObserver = notificationCenter.addObserver(
            forName: .EKEventStoreChanged, object: nil, queue: nil
        ) { [weak self] _ in
            self?.invalidate()
        }
    }

    deinit {
        if let changeObserver { notificationCenter.removeObserver(changeObserver) }
    }

    /// Count of cached EventKit store invalidations (external notifications, explicit resets, and writes).
    public var storeResetCount: Int { cache.withLock { $0.resetCount } }

    /// Clears the cached `EKEventStore` so the next read creates a fresh store.
    public func invalidate() {
        let previous = cache.withLock { cache in
            let store = cache.store
            cache.store = nil
            cache.resetCount += 1
            return store
        }
        withExtendedLifetime(previous) {}
    }

    private func eventStoreForRead() -> EKEventStore {
        let (existing, generation) = cache.withLock { ($0.store, $0.resetCount) }
        if let existing { return existing.value }
        let fresh = CachedStore(value: EKEventStore())
        cache.withLock { cache in
            if cache.resetCount == generation { cache.store = fresh }
        }
        return fresh.value
    }

    public func authorizationStatus() -> CalendarsAccessStatus {
        LiveSystemEnvironment.calendarsAuthorizationStatus()
    }

    public func fetchCalendars() throws -> [CalendarInfo] {
        try read { store in
            let defaultId = store.defaultCalendarForNewEvents?.calendarIdentifier
            return try store.calendars(for: .event).map { calendar in
                guard let source = calendar.source else {
                    throw GrannyError(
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
                    throw GrannyError(
                        code: "calendar_read_failed",
                        message: "Calendar \(id) became unavailable while reading Events.",
                        exitCode: .runtimeOrUncertainFailure
                    )
                }
                return calendar
            }
            return try events(in: store, from: startDate, to: endDate, calendars: calendars).map {
                try eventRecord($0, includeDetails: false)
            }
        }
    }

    public func fetchEventCandidates(eventIdentifier: String, occurrenceDate: Date?) throws -> [CalendarEventRecord] {
        try read { store in
            try eventCandidates(in: store, identifier: eventIdentifier, date: occurrenceDate).map {
                try eventRecord($0, includeDetails: true)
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
        return try operations.withLock { _ in
            let eventStore = eventStoreForRead()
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

    /// Discard the store after a write so read-back cannot see unsaved or cached EKObjects.
    func write<Value: Sendable>(_ operation: (EKEventStore) throws -> Value) throws -> Value {
        try authorizationStatus().requireFullAccess()
        return try operations.withLock { _ in
            defer { invalidate() }
            let writer = EKEventStore()
            writer.refreshSourcesIfNecessary()
            do {
                return try operation(writer)
            } catch let error as GrannyError {
                throw error
            } catch let error as NSError {
                try authorizationStatus().requireFullAccess()
                throw calendarWriteError(error)
            }
        }
    }
}

import Foundation
import GrannyCore

/// Store-level mutation payload used by `CalendarService` when creating an Event.
public struct CalendarStoreCreateInput: Sendable, Equatable {
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let allDay: Bool
    public let calendarId: String
    public let location: String?
    public let notes: String?
    public let url: String?
    public let availability: CalendarAvailability?
    public let alarms: [CalendarAlarm]
    public let recurrence: CalendarRecurrence?

    public init(
        title: String,
        startDate: Date,
        endDate: Date,
        allDay: Bool,
        calendarId: String,
        location: String? = nil,
        notes: String? = nil,
        url: String? = nil,
        availability: CalendarAvailability? = nil,
        alarms: [CalendarAlarm] = [],
        recurrence: CalendarRecurrence? = nil
    ) {
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.allDay = allDay
        self.calendarId = calendarId
        self.location = location
        self.notes = notes
        self.url = url
        self.availability = availability
        self.alarms = alarms
        self.recurrence = recurrence
    }
}

/// Store-level mutation payload used by `CalendarService` when updating an Event or Occurrence.
public struct CalendarStoreUpdateInput: Sendable, Equatable {
    public let target: CalendarEventRecord
    public let span: CalendarSpan
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let allDay: Bool
    public let calendarId: String
    public let location: String?
    public let notes: String?
    public let url: String?
    public let availability: CalendarAvailability?
    public let alarms: [CalendarAlarm]

    public init(
        target: CalendarEventRecord,
        span: CalendarSpan,
        title: String,
        startDate: Date,
        endDate: Date,
        allDay: Bool,
        calendarId: String,
        location: String? = nil,
        notes: String? = nil,
        url: String? = nil,
        availability: CalendarAvailability? = nil,
        alarms: [CalendarAlarm] = []
    ) {
        self.target = target
        self.span = span
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.allDay = allDay
        self.calendarId = calendarId
        self.location = location
        self.notes = notes
        self.url = url
        self.availability = availability
        self.alarms = alarms
    }
}

/// Single boundary seam abstracting Apple EventKit for production and fixture tests.
public protocol CalendarStore: Sendable {
    func authorizationStatus() -> CalendarsAccessStatus
    func fetchCalendars() throws -> [CalendarInfo]
    func fetchEvents(from startDate: Date, to endDate: Date, calendarIDs: [String]) throws -> [CalendarEventRecord]
    func fetchEventCandidates(eventIdentifier: String, occurrenceDate: Date?) throws -> [CalendarEventRecord]
    func createEvent(_ input: CalendarStoreCreateInput) throws -> CalendarEventRecord
    func updateEvent(_ input: CalendarStoreUpdateInput) throws -> CalendarEventRecord
    func deleteEvent(_ target: CalendarEventRecord, span: CalendarSpan) throws
}

/// Deterministic in-memory `CalendarStore` for unit and acceptance tests.
public final class FixtureCalendarStore: CalendarStore, @unchecked Sendable {
    public struct RecordedMutation: Sendable, Equatable {
        public let kind: String
        public let eventIdentifier: String
        public let span: CalendarSpan?
        public let calendarId: String?

        public init(kind: String, eventIdentifier: String, span: CalendarSpan? = nil, calendarId: String? = nil) {
            self.kind = kind
            self.eventIdentifier = eventIdentifier
            self.span = span
            self.calendarId = calendarId
        }
    }

    private let lock = NSLock()
    private var statusValue: CalendarsAccessStatus
    private var calendarsValue: [CalendarInfo]
    private var eventsValue: [CalendarEventRecord]
    private var failedCalendarIDsValue: Set<String>
    private var failReadBackAfterCreateValue: Bool
    private var mutationsValue: [RecordedMutation] = []
    private var nextEventNumber = 1

    public init(
        status: CalendarsAccessStatus = .granted,
        calendars: [CalendarInfo] = [],
        events: [CalendarEventRecord] = [],
        failedCalendarIDs: Set<String> = [],
        failReadBackAfterCreate: Bool = false
    ) {
        self.statusValue = status
        self.calendarsValue = calendars
        self.eventsValue = events
        self.failedCalendarIDsValue = failedCalendarIDs
        self.failReadBackAfterCreateValue = failReadBackAfterCreate
    }

    public var mutations: [RecordedMutation] {
        lock.withLock { mutationsValue }
    }

    public var allEvents: [CalendarEventRecord] {
        lock.withLock { eventsValue }
    }

    public func authorizationStatus() -> CalendarsAccessStatus {
        lock.withLock { statusValue }
    }

    public func fetchCalendars() throws -> [CalendarInfo] {
        lock.withLock { calendarsValue }
    }

    public func fetchEvents(
        from startDate: Date,
        to endDate: Date,
        calendarIDs: [String]
    ) throws -> [CalendarEventRecord] {
        try lock.withLock {
            let requested = Set(calendarIDs)
            for id in calendarIDs where failedCalendarIDsValue.contains(id) {
                throw GrannyError(
                    code: "calendar_read_failed",
                    message: "Failed to read Calendar \(id).",
                    exitCode: .runtimeOrUncertainFailure
                )
            }
            return eventsValue.filter { event in
                requested.contains(event.calendarId)
                    && event.endDate >= startDate
                    && event.startDate <= endDate
            }
        }
    }

    public func fetchEventCandidates(eventIdentifier: String, occurrenceDate: Date?) throws -> [CalendarEventRecord] {
        lock.withLock {
            eventsValue.filter { event in
                event.eventIdentifier == eventIdentifier
                    || (event.externalIdentifier != nil && event.externalIdentifier == eventIdentifier)
            }
        }
    }

    public func createEvent(_ input: CalendarStoreCreateInput) throws -> CalendarEventRecord {
        try lock.withLock {
            guard let calendar = calendarsValue.first(where: { $0.id == input.calendarId }) else {
                throw GrannyError(
                    code: "calendar_not_found",
                    message: "Calendar \(input.calendarId) not found.",
                    exitCode: .notFound
                )
            }
            let identifier = "evt-created-\(nextEventNumber)"
            nextEventNumber += 1
            let created = CalendarEventRecord(
                eventIdentifier: identifier,
                externalIdentifier: "ext-\(identifier)",
                title: input.title,
                startDate: input.startDate,
                endDate: input.endDate,
                occurrenceDate: input.recurrence != nil ? input.startDate : nil,
                isDetached: false,
                allDay: input.allDay,
                calendarId: calendar.id,
                calendarTitle: calendar.title,
                source: calendar.source,
                location: input.location,
                notes: input.notes,
                url: input.url,
                availability: input.availability ?? .busy,
                isRecurring: input.recurrence != nil,
                alarms: input.alarms,
                recurrence: input.recurrence
            )
            mutationsValue.append(RecordedMutation(
                kind: "create",
                eventIdentifier: identifier,
                calendarId: calendar.id
            ))
            if !failReadBackAfterCreateValue {
                eventsValue.append(created)
            }
            return created
        }
    }

    public func updateEvent(_ input: CalendarStoreUpdateInput) throws -> CalendarEventRecord {
        try lock.withLock {
            guard let calendar = calendarsValue.first(where: { $0.id == input.calendarId }) else {
                throw GrannyError(
                    code: "calendar_not_found",
                    message: "Calendar \(input.calendarId) not found.",
                    exitCode: .notFound
                )
            }
            let targetOccurrence = input.target.occurrenceDate ?? input.target.startDate
            let updated = Self.makeUpdatedRecord(
                from: input.target,
                input: input,
                calendar: calendar,
                range: DateInterval(start: input.startDate, end: input.endDate),
                detached: input.target.isRecurring && input.span == .this ? true : input.target.isDetached
            )
            let matched = applyUpdate(
                input: input,
                calendar: calendar,
                targetOccurrence: targetOccurrence,
                singleReplacement: updated
            )
            guard matched else {
                throw GrannyError(
                    code: "event_not_found",
                    message: "Event \(input.target.eventIdentifier) not found.",
                    exitCode: .notFound
                )
            }
            mutationsValue.append(RecordedMutation(
                kind: "update",
                eventIdentifier: input.target.eventIdentifier,
                span: input.span,
                calendarId: calendar.id
            ))
            return updated
        }
    }

    private func applyUpdate(
        input: CalendarStoreUpdateInput,
        calendar: CalendarInfo,
        targetOccurrence: Date,
        singleReplacement: CalendarEventRecord
    ) -> Bool {
        var matched = false
        let shift = input.startDate.timeIntervalSince(input.target.startDate)
        let duration = input.endDate.timeIntervalSince(input.startDate)
        for idx in eventsValue.indices {
            let current = eventsValue[idx]
            guard current.eventIdentifier == input.target.eventIdentifier else { continue }
            let currentOcc = current.occurrenceDate ?? current.startDate
            if input.span == .future && input.target.isRecurring {
                if currentOcc >= targetOccurrence {
                    let shiftedStart = current.startDate.addingTimeInterval(shift)
                    eventsValue[idx] = Self.makeUpdatedRecord(
                        from: current,
                        input: input,
                        calendar: calendar,
                        range: DateInterval(start: shiftedStart, duration: max(0, duration)),
                        detached: current.isDetached
                    )
                    matched = true
                }
            } else if abs(currentOcc.timeIntervalSince(targetOccurrence)) <= 1 {
                eventsValue[idx] = singleReplacement
                matched = true
                break
            }
        }
        return matched
    }

    private static func makeUpdatedRecord(
        from base: CalendarEventRecord,
        input: CalendarStoreUpdateInput,
        calendar: CalendarInfo,
        range: DateInterval,
        detached: Bool
    ) -> CalendarEventRecord {
        CalendarEventRecord(
            eventIdentifier: base.eventIdentifier,
            externalIdentifier: base.externalIdentifier,
            title: input.title,
            startDate: range.start,
            endDate: range.end,
            occurrenceDate: detached ? base.canonicalOccurrenceStart : (base.isRecurring ? range.start : nil),
            isDetached: detached,
            allDay: input.allDay,
            calendarId: calendar.id,
            calendarTitle: calendar.title,
            source: calendar.source,
            location: input.location,
            notes: input.notes,
            url: input.url,
            availability: input.availability ?? base.availability,
            isRecurring: base.isRecurring,
            alarms: input.alarms,
            recurrence: base.recurrence,
            organizer: base.organizer,
            attendees: base.attendees
        )
    }

    public func deleteEvent(_ target: CalendarEventRecord, span: CalendarSpan) throws {
        try lock.withLock {
            let targetOccurrence = target.occurrenceDate ?? target.startDate
            let beforeCount = eventsValue.count
            eventsValue.removeAll { current in
                guard current.eventIdentifier == target.eventIdentifier else { return false }
                let currentOcc = current.occurrenceDate ?? current.startDate
                if span == .future && target.isRecurring {
                    return currentOcc >= targetOccurrence
                }
                return abs(currentOcc.timeIntervalSince(targetOccurrence)) <= 1
            }
            guard eventsValue.count < beforeCount else {
                throw GrannyError(
                    code: "event_not_found",
                    message: "Event \(target.eventIdentifier) not found.",
                    exitCode: .notFound
                )
            }
            mutationsValue.append(RecordedMutation(
                kind: "delete",
                eventIdentifier: target.eventIdentifier,
                span: span,
                calendarId: target.calendarId
            ))
        }
    }
}

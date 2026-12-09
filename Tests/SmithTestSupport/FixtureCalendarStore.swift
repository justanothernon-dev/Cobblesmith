import Foundation
import CobbleCalendar
import SmithCore

/// Deterministic in-memory `CalendarStore` for unit and acceptance tests.
package final class FixtureCalendarStore: CalendarStore, @unchecked Sendable {
    package struct RecordedMutation: Sendable, Equatable {
        package let kind: String
        package let eventIdentifier: String
        package let span: CalendarSpan?
        package let calendarId: String?

        package init(kind: String, eventIdentifier: String, span: CalendarSpan? = nil, calendarId: String? = nil) {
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

    package init(
        status: CalendarsAccessStatus = .granted,
        calendars: [CalendarInfo] = [],
        events: [CalendarEventRecord] = [],
        failedCalendarIDs: Set<String> = [],
        failReadBackAfterCreate: Bool = false
    ) {
        self.statusValue = status
        self.calendarsValue = calendars
        // Like EventKit, only a recurring or detached Event reports an Occurrence date.
        self.eventsValue = events.map(Self.withoutOneOffOccurrenceDate)
        self.failedCalendarIDsValue = failedCalendarIDs
        self.failReadBackAfterCreateValue = failReadBackAfterCreate
    }

    package var mutations: [RecordedMutation] {
        lock.withLock { mutationsValue }
    }

    package var allEvents: [CalendarEventRecord] {
        lock.withLock { eventsValue }
    }

    package func authorizationStatus() -> CalendarsAccessStatus {
        lock.withLock { statusValue }
    }

    package func fetchCalendars() throws -> [CalendarInfo] {
        lock.withLock { calendarsValue }
    }

    package func fetchEvents(
        from startDate: Date,
        to endDate: Date,
        calendarIDs: [String]
    ) throws -> [CalendarEventRecord] {
        try lock.withLock {
            let requested = Set(calendarIDs)
            for id in calendarIDs where failedCalendarIDsValue.contains(id) {
                throw SmithError(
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

    package func fetchEventCandidates(eventIdentifier: String, occurrenceDate: Date?) throws -> [CalendarEventRecord] {
        lock.withLock {
            eventsValue.filter { event in
                guard event.eventIdentifier == eventIdentifier
                    || (event.externalIdentifier != nil && event.externalIdentifier == eventIdentifier)
                else { return false }
                // EventKit looks within a day of the requested date, by scheduled or moved start.
                guard let occurrenceDate else { return true }
                return [event.occurrenceDate, event.startDate].compactMap { $0 }
                    .contains { abs($0.timeIntervalSince(occurrenceDate)) <= 86_400 }
            }
        }
    }

    package func apply(_ plan: CalendarMutationPlan) throws -> CalendarEventRecord {
        switch plan.operation {
        case .create: try create(plan.draft)
        case let .update(target, span): try update(target, to: plan.draft, span: span)
        }
    }

    private func create(_ input: CalendarEventRecord) throws -> CalendarEventRecord {
        try lock.withLock {
            guard let calendar = calendarsValue.first(where: { $0.id == input.calendarId }) else {
                throw SmithError(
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

    private func update(
        _ target: CalendarEventRecord, to draft: CalendarEventRecord, span: CalendarSpan
    ) throws -> CalendarEventRecord {
        try lock.withLock {
            guard let calendar = calendarsValue.first(where: { $0.id == draft.calendarId }) else {
                throw SmithError(
                    code: "calendar_not_found",
                    message: "Calendar \(draft.calendarId) not found.",
                    exitCode: .notFound
                )
            }
            let updated = Self.makeUpdatedRecord(
                from: target,
                draft: draft,
                calendar: calendar,
                range: DateInterval(start: draft.startDate, end: draft.endDate),
                detached: target.isRecurring && span == .this ? true : target.isDetached
            )
            guard applyUpdate(target, to: draft, span: span, calendar: calendar, singleReplacement: updated) else {
                throw SmithError(
                    code: "event_not_found",
                    message: "Event \(target.eventIdentifier) not found.",
                    exitCode: .notFound
                )
            }
            mutationsValue.append(RecordedMutation(
                kind: "update",
                eventIdentifier: target.eventIdentifier,
                span: span,
                calendarId: calendar.id
            ))
            return updated
        }
    }

    private func applyUpdate(
        _ target: CalendarEventRecord,
        to draft: CalendarEventRecord,
        span: CalendarSpan,
        calendar: CalendarInfo,
        singleReplacement: CalendarEventRecord
    ) -> Bool {
        var matched = false
        let targetOccurrence = target.occurrenceDate ?? target.startDate
        let shift = draft.startDate.timeIntervalSince(target.startDate)
        let duration = draft.endDate.timeIntervalSince(draft.startDate)
        for idx in eventsValue.indices {
            let current = eventsValue[idx]
            guard current.eventIdentifier == target.eventIdentifier else { continue }
            let currentOcc = current.occurrenceDate ?? current.startDate
            if span == .future && target.isRecurring {
                if currentOcc >= targetOccurrence {
                    let shiftedStart = current.startDate.addingTimeInterval(shift)
                    eventsValue[idx] = Self.makeUpdatedRecord(
                        from: current,
                        draft: draft,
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

    package func deleteEvent(_ target: CalendarEventRecord, span: CalendarSpan) throws {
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
                throw SmithError(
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

private extension FixtureCalendarStore {
    static func withoutOneOffOccurrenceDate(_ event: CalendarEventRecord) -> CalendarEventRecord {
        guard !event.isRecurring, !event.isDetached, event.occurrenceDate != nil else { return event }
        return CalendarEventRecord(
            eventIdentifier: event.eventIdentifier, externalIdentifier: event.externalIdentifier, title: event.title,
            startDate: event.startDate, endDate: event.endDate, allDay: event.allDay, calendarId: event.calendarId,
            calendarTitle: event.calendarTitle, source: event.source, location: event.location, notes: event.notes,
            url: event.url, availability: event.availability, alarms: event.alarms, recurrence: event.recurrence,
            organizer: event.organizer, attendees: event.attendees
        )
    }

    static func makeUpdatedRecord(
        from base: CalendarEventRecord,
        draft: CalendarEventRecord,
        calendar: CalendarInfo,
        range: DateInterval,
        detached: Bool
    ) -> CalendarEventRecord {
        CalendarEventRecord(
            eventIdentifier: base.eventIdentifier,
            externalIdentifier: base.externalIdentifier,
            title: draft.title,
            startDate: range.start,
            endDate: range.end,
            occurrenceDate: detached ? (base.occurrenceDate ?? base.startDate) : (base.isRecurring ? range.start : nil),
            isDetached: detached,
            allDay: draft.allDay,
            calendarId: calendar.id,
            calendarTitle: calendar.title,
            source: calendar.source,
            location: draft.location,
            notes: draft.notes,
            url: draft.url,
            availability: draft.availability ?? base.availability,
            isRecurring: base.isRecurring,
            alarms: draft.alarms,
            recurrence: base.recurrence,
            organizer: base.organizer,
            attendees: base.attendees
        )
    }
}

import EventKit
import Foundation
import SmithCore

extension LiveEventKitCalendarStore {
    public func apply(_ plan: CalendarMutationPlan) throws -> CalendarEventRecord {
        switch plan.operation {
        case .create: try create(plan.draft)
        case let .update(target, span): try update(target, to: plan.draft, span: span)
        }
    }

    private func create(_ draft: CalendarEventRecord) throws -> CalendarEventRecord {
        try write { store in
            let event = EKEvent(eventStore: store)
            event.calendar = try writableCalendar(draft.calendarId, in: store)
            event.title = draft.title
            setDates(of: draft, on: event)
            event.location = draft.location
            event.notes = draft.notes
            event.url = draft.url.flatMap(URL.init(string:))
            if let availability = draft.availability { event.availability = availability.native }
            event.alarms = draft.alarms.map { EKAlarm(relativeOffset: Double($0.relativeOffsetSeconds)) }
            if let rule = draft.recurrence { event.addRecurrenceRule(try rule.native()) }
            return try save(event, in: store, span: .thisEvent, action: "create")
        }
    }

    private func update(
        _ target: CalendarEventRecord, to draft: CalendarEventRecord, span: CalendarSpan
    ) throws -> CalendarEventRecord {
        try write { store in
            let event = try writableEvent(target, in: store)
            if draft.calendarId != target.calendarId {
                let calendar = try writableCalendar(draft.calendarId, in: store)
                guard let source = calendar.source, source.sourceIdentifier == event.calendar.source?.sourceIdentifier
                else { throw crossSourceMove() }
                event.calendar = calendar
            }
            // Only touch edited properties. In particular, an unedited alarm can carry a location or absolute date.
            if draft.title != target.title { event.title = draft.title }
            if draft.allDay != target.allDay || draft.startDate != target.startDate || draft.endDate != target.endDate {
                setDates(of: draft, on: event)
            }
            if draft.location != target.location { event.location = draft.location }
            if draft.notes != target.notes { event.notes = draft.notes }
            if draft.url != target.url { event.url = draft.url.flatMap(URL.init(string:)) }
            if let availability = draft.availability, availability != target.availability {
                event.availability = availability.native
            }
            if draft.alarms != target.alarms {
                event.alarms = draft.alarms.map { EKAlarm(relativeOffset: Double($0.relativeOffsetSeconds)) }
            }
            return try save(event, in: store, span: span.native, action: "update")
        }
    }

    private func setDates(of draft: CalendarEventRecord, on event: EKEvent) {
        event.isAllDay = draft.allDay
        event.startDate = draft.startDate
        event.endDate = draft.allDay
            ? CalendarCivilDayCodec.eventKitEnd(fromExclusiveEnd: draft.endDate) : draft.endDate
    }

    public func deleteEvent(_ target: CalendarEventRecord, span: CalendarSpan) throws {
        try write { store in
            let event = try writableEvent(target, in: store)
            try store.remove(event, span: span.native, commit: true)
        }
    }

    private func writableEvent(_ target: CalendarEventRecord, in store: EKEventStore) throws -> EKEvent {
        let date = target.canonicalOccurrenceStart
        var candidates = eventCandidates(in: store, identifier: target.eventIdentifier, date: date)
        if let date, date != target.startDate {
            candidates += eventCandidates(in: store, identifier: target.eventIdentifier, date: target.startDate)
        }
        // Revalidate the original snapshot before committing. A concurrently moved or changed Event needs review.
        for candidate in candidates {
            guard try eventRecord(candidate, calendar: civilCalendar).isSameSnapshot(as: target) else { continue }
            _ = try writableCalendar(target.calendarId, in: store)
            return candidate
        }
        throw SmithError(
            code: "event_changed", message: "The Event changed or disappeared. Read it again before writing.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    private func writableCalendar(_ id: String, in store: EKEventStore) throws -> EKCalendar {
        guard let calendar = store.calendar(withIdentifier: id), calendar.allowedEntityTypes.contains(.event) else {
            throw SmithError(code: "calendar_not_found", message: "The Calendar was not found.", exitCode: .notFound)
        }
        guard calendar.allowsContentModifications else { throw readOnlyCalendar(calendar.title) }
        return calendar
    }

    private func save(
        _ event: EKEvent, in store: EKEventStore, span: EKSpan, action: String
    ) throws -> CalendarEventRecord {
        try store.save(event, span: span, commit: true)
        do {
            return try eventRecord(event, calendar: civilCalendar)
        } catch {
            throw unverifiedCalendarWrite(action)
        }
    }
}

extension CalendarEventRecord {
    /// An invitee's RSVP changes only the participants, which a write never touches.
    func isSameSnapshot(as other: CalendarEventRecord) -> Bool {
        var lhs = self
        var rhs = other
        lhs.organizer = nil
        rhs.organizer = nil
        lhs.attendees = []
        rhs.attendees = []
        return lhs == rhs
    }
}

func calendarWriteError(_ error: NSError) -> SmithError {
    if error.domain == EKErrorDomain {
        switch EKError.Code(rawValue: error.code) {
        case .calendarReadOnly, .calendarIsImmutable: return readOnlyCalendar("target")
        case .eventStoreNotAuthorized:
            return SmithError(
                code: "calendars_permission_required", message: "EventKit denied Calendars access.",
                exitCode: .permissionOrGuardBlocked, missingPermission: "calendars",
                remediation: "Run cobble authorize in an interactive terminal to set up Calendars Full Access."
            )
        case .sourceMismatch: return crossSourceMove()
        default: break
        }
    }
    return SmithError(
        code: "calendar_write_failed", message: "EventKit could not commit the change. \(error.localizedDescription)",
        exitCode: .runtimeOrUncertainFailure
    )
}

private extension CalendarSpan {
    var native: EKSpan { self == .future ? .futureEvents : .thisEvent }
}

private extension CalendarAvailability {
    var native: EKEventAvailability {
        switch self {
        case .busy: .busy
        case .free: .free
        case .tentative: .tentative
        case .unavailable: .unavailable
        }
    }
}

private extension CalendarRecurrence {
    func native() throws -> EKRecurrenceRule {
        let cadence: EKRecurrenceFrequency = switch frequency {
        case .daily: .daily
        case .weekly: .weekly
        case .monthly: .monthly
        case .yearly: .yearly
        }
        let end: EKRecurrenceEnd?
        if let occurrenceCount {
            end = EKRecurrenceEnd(occurrenceCount: occurrenceCount)
        } else if let endDate {
            end = try EKRecurrenceEnd(end: Date.ISO8601FormatStyle().parse(endDate))
        } else {
            end = nil
        }
        return EKRecurrenceRule(recurrenceWith: cadence, interval: interval, end: end)
    }
}

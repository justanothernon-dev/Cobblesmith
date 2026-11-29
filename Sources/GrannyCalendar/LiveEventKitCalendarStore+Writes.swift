import EventKit
import Foundation
import GrannyCore

extension LiveEventKitCalendarStore {
    public func createEvent(_ input: CalendarStoreCreateInput) throws -> CalendarEventRecord {
        try write { store in
            let event = EKEvent(eventStore: store)
            event.calendar = try writableCalendar(input.calendarId, in: store)
            event.title = input.title
            event.isAllDay = input.allDay
            event.startDate = input.startDate
            // EventKit all-day endDate is inclusive (23:59:59 of the last local day).
            event.endDate = input.allDay ? input.endDate.addingTimeInterval(-1) : input.endDate
            event.location = input.location
            event.notes = input.notes
            event.url = input.url.flatMap(URL.init(string:))
            if let availability = input.availability { event.availability = availability.native }
            event.alarms = input.alarms.map { EKAlarm(relativeOffset: Double($0.relativeOffsetSeconds)) }
            if let rule = input.recurrence { event.addRecurrenceRule(try rule.native()) }
            return try save(event, in: store, span: .thisEvent, action: "create")
        }
    }

    public func updateEvent(_ input: CalendarStoreUpdateInput) throws -> CalendarEventRecord {
        try write { store in
            let target = input.target
            let event = try writableEvent(target, in: store)
            if input.calendarId != target.calendarId {
                let calendar = try writableCalendar(input.calendarId, in: store)
                guard let source = calendar.source, source.sourceIdentifier == event.calendar.source?.sourceIdentifier
                else { throw crossSourceMove() }
                event.calendar = calendar
            }
            // Only touch edited properties. In particular, an unedited alarm can carry a location or absolute date.
            if input.title != target.title { event.title = input.title }
            if input.allDay != target.allDay || input.startDate != target.startDate || input.endDate != target.endDate {
                event.isAllDay = input.allDay
                event.startDate = input.startDate
                event.endDate = input.allDay ? input.endDate.addingTimeInterval(-1) : input.endDate
            }
            if input.location != target.location { event.location = input.location }
            if input.notes != target.notes { event.notes = input.notes }
            if input.url != target.url { event.url = input.url.flatMap(URL.init(string:)) }
            if let availability = input.availability, availability != target.availability {
                event.availability = availability.native
            }
            if input.alarms != target.alarms {
                event.alarms = input.alarms.map { EKAlarm(relativeOffset: Double($0.relativeOffsetSeconds)) }
            }
            return try save(event, in: store, span: input.span.native, action: "update")
        }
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
        for candidate in candidates where try eventRecord(candidate) == target {
            _ = try writableCalendar(target.calendarId, in: store)
            return candidate
        }
        throw GrannyError(
            code: "event_changed", message: "The Event changed or disappeared. Read it again before writing.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    private func writableCalendar(_ id: String, in store: EKEventStore) throws -> EKCalendar {
        guard let calendar = store.calendar(withIdentifier: id), calendar.allowedEntityTypes.contains(.event) else {
            throw GrannyError(code: "calendar_not_found", message: "The Calendar was not found.", exitCode: .notFound)
        }
        guard calendar.allowsContentModifications else { throw readOnlyCalendar(calendar.title) }
        return calendar
    }

    private func save(
        _ event: EKEvent, in store: EKEventStore, span: EKSpan, action: String
    ) throws -> CalendarEventRecord {
        try store.save(event, span: span, commit: true)
        do {
            return try eventRecord(event)
        } catch {
            throw unverifiedCalendarWrite(action)
        }
    }
}

func calendarWriteError(_ error: NSError) -> GrannyError {
    if error.domain == EKErrorDomain {
        switch EKError.Code(rawValue: error.code) {
        case .calendarReadOnly, .calendarIsImmutable: return readOnlyCalendar("target")
        case .eventStoreNotAuthorized:
            return GrannyError(
                code: "calendars_permission_required", message: "EventKit denied Calendars access.",
                exitCode: .permissionOrGuardBlocked, missingPermission: "calendars",
                remediation: "Run granny authorize in an interactive terminal to set up Calendars Full Access."
            )
        case .sourceMismatch: return crossSourceMove()
        default: break
        }
    }
    return GrannyError(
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

import Foundation
import GrannyCore

extension CalendarService {
    public func create(_ request: CalendarCreateRequest) throws -> CalendarWriteOutput {
        try store.authorizationStatus().requireFullAccess()
        try validateCalendarFields(
            title: request.title, url: request.url, availability: request.availability, attendees: request.attendees
        )
        let range = try writeDates(start: request.start, end: request.end, allDay: request.allDay)
        let target = try destination(title: request.calendar, source: request.source, inventory: store.fetchCalendars())
        let draft = CalendarEventRecord(
            eventIdentifier: "", title: request.title, startDate: range.start, endDate: range.end,
            allDay: request.allDay, calendarId: target.id, calendarTitle: target.title, source: target.source,
            location: request.location.flatMap { $0.isEmpty ? nil : $0 },
            notes: request.notes.flatMap { $0.isEmpty ? nil : $0 },
            url: request.url.flatMap { $0.isEmpty ? nil : $0 },
            availability: request.availability, alarms: try request.alarms.map(CalendarAlarm.init(duration:)),
            recurrence: try recurrence(for: request, start: range.start)
        )
        if request.dryRun { return writeReceipt("create", record: draft, dryRun: true) }
        let saved = try store.createEvent(CalendarStoreCreateInput(
            title: draft.title, startDate: draft.startDate, endDate: draft.endDate, allDay: draft.allDay,
            calendarId: draft.calendarId, location: draft.location, notes: draft.notes, url: draft.url,
            availability: draft.availability, alarms: draft.alarms, recurrence: draft.recurrence
        ))
        let verified = try readBack(saved, expecting: draft, action: "create")
        return writeReceipt("create", record: verified)
    }

    public func update(_ request: CalendarUpdateRequest) throws -> CalendarWriteOutput {
        try store.authorizationStatus().requireFullAccess()
        try validateCalendarFields(
            title: request.title, url: request.url, availability: request.availability, attendees: request.attendees
        )
        guard request.alarms.isEmpty || !request.clearAlarms else {
            throw usageError("Use --alarm or --clear-alarms in one update.")
        }
        let existing = try OccurrenceResolver(store: store).resolve(request.id)
        let inventory = try store.fetchCalendars()
        let origin = try writableCalendar(for: existing, in: inventory)
        var draft = existing
        if request.calendar != nil || request.source != nil {
            let target = try destination(title: request.calendar, source: request.source, inventory: inventory)
            guard (target.sourceIdentifier ?? target.source) == (origin.sourceIdentifier ?? origin.source) else {
                throw crossSourceMove()
            }
            draft.calendarId = target.id
            draft.calendarTitle = target.title
            draft.source = target.source
        }
        draft.allDay = request.allDay ?? existing.allDay
        let range = try writeDates(start: request.start, end: request.end, allDay: draft.allDay, existing: existing)
        draft.startDate = range.start
        draft.endDate = range.end
        draft.title = request.title ?? existing.title
        if let location = request.location { draft.location = location.isEmpty ? nil : location }
        if let notes = request.notes { draft.notes = notes.isEmpty ? nil : notes }
        if let url = request.url { draft.url = url.isEmpty ? nil : url }
        draft.availability = request.availability ?? existing.availability
        if request.clearAlarms || !request.alarms.isEmpty {
            draft.alarms = try request.alarms.map(CalendarAlarm.init(duration:))
        }
        if request.dryRun {
            return writeReceipt("update", record: draft, before: existing, span: request.span, dryRun: true)
        }
        let input = CalendarStoreUpdateInput(
            target: existing, span: request.span, title: draft.title, startDate: draft.startDate,
            endDate: draft.endDate, allDay: draft.allDay, calendarId: draft.calendarId,
            location: draft.location, notes: draft.notes, url: draft.url, availability: draft.availability,
            alarms: draft.alarms
        )
        // Saving an unchanged recurring Event can detach it or split its series.
        let saved = draft == existing ? existing : try store.updateEvent(input)
        let verified = try readBack(saved, expecting: draft, before: existing, action: "update")
        return writeReceipt("update", record: verified, before: existing, span: request.span)
    }

    public func delete(_ request: CalendarDeleteRequest) throws -> CalendarWriteOutput {
        try store.authorizationStatus().requireFullAccess()
        let resolver = OccurrenceResolver(store: store)
        let existing = try resolver.resolve(request.id)
        _ = try writableCalendar(for: existing, in: store.fetchCalendars())
        if !request.dryRun {
            try store.deleteEvent(existing, span: request.span)
            do {
                guard try store.fetchCalendars().contains(where: { $0.id == existing.calendarId }),
                      try resolver.find(OccurrenceResolver.id(for: existing)) == nil else {
                    throw unverifiedCalendarWrite("delete")
                }
            } catch {
                throw unverifiedCalendarWrite("delete")
            }
        }
        return writeReceipt("delete", record: existing, before: existing, span: request.span, dryRun: request.dryRun)
    }

    private func readBack(
        _ saved: CalendarEventRecord, expecting draft: CalendarEventRecord, before: CalendarEventRecord? = nil,
        action: String
    ) throws -> CalendarEventRecord {
        do {
            let persisted = try OccurrenceResolver(store: store).resolve(OccurrenceResolver.id(for: saved))
            let requested = Set(changes(from: before, to: draft).map(\.field))
            let mismatches = changes(from: draft, to: persisted)
            guard persisted.calendarId == draft.calendarId,
                  !mismatches.contains(where: { requested.contains($0.field) }) else {
                throw unverifiedCalendarWrite(action)
            }
            return persisted
        } catch {
            throw unverifiedCalendarWrite(action)
        }
    }

    private func destination(title: String?, source: String?, inventory: [CalendarInfo]) throws -> CalendarInfo {
        guard source == nil || title != nil else { throw usageError("--source requires --calendar.") }
        guard let name = title ?? config?.defaultCalendar?.title else {
            throw GrannyError(
                code: "calendar_required", message: "Specify --calendar or configure calendar.defaultCalendar.",
                exitCode: .usageError
            )
        }
        let sourceName = title == nil ? config?.defaultCalendar?.source : source
        let rule = GrannyCalendarSelectionRule(title: name, source: sourceName)
        let match = try CalendarSelection.resolve(rule, in: inventory)
        guard match.writable else { throw readOnlyCalendar(match.title) }
        return match
    }

    private func writableCalendar(for event: CalendarEventRecord, in inventory: [CalendarInfo]) throws -> CalendarInfo {
        guard let match = inventory.first(where: { $0.id == event.calendarId }) else {
            throw GrannyError(
                code: "calendar_not_found", message: "The Event's Calendar was not found.", exitCode: .notFound
            )
        }
        guard match.writable else { throw readOnlyCalendar(match.title) }
        return match
    }
}

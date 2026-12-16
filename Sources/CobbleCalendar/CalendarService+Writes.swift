import Foundation
import SmithCore

extension CalendarService {
    public func create(_ request: CalendarCreateRequest) throws -> CalendarWriteOutput {
        try store.authorizationStatus().requireFullAccess()
        try validateCalendarFields(title: request.title, url: request.url)
        let range = try writeDates(start: request.start, end: request.end, allDay: request.allDay)
        let target = try destination(title: request.calendar, source: request.source, inventory: store.fetchCalendars())
        let draft = CalendarEventRecord(
            eventIdentifier: "", title: request.title, startDate: range.start, endDate: range.end,
            allDay: request.allDay, calendarId: target.id, calendarTitle: target.title, source: target.source,
            location: request.location.flatMap { $0.isEmpty ? nil : $0 },
            notes: request.notes.flatMap { $0.isEmpty ? nil : $0 },
            url: request.url.flatMap { $0.isEmpty ? nil : $0 },
            availability: nil, alarms: try request.alarms.map(CalendarAlarm.init(duration:)),
            recurrence: try recurrence(for: request, start: range.start)
        )
        let saved = try store.apply(CalendarMutationPlan(operation: .create, draft: draft))
        let verified = try readBack(saved, expecting: draft, action: "create")
        return writeReceipt("create", record: verified)
    }

    public func update(_ request: CalendarUpdateRequest) throws -> CalendarWriteOutput {
        try store.authorizationStatus().requireFullAccess()
        try validateCalendarFields(title: request.title, url: request.url)
        try validateClear(request)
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
        if request.clear.contains(.location) { draft.location = nil }
        if request.clear.contains(.notes) { draft.notes = nil }
        if request.clear.contains(.url) { draft.url = nil }
        if request.clear.contains(.alarms) || !request.alarms.isEmpty {
            draft.alarms = try request.alarms.map(CalendarAlarm.init(duration:))
        }
        let plan = CalendarMutationPlan(operation: .update(target: existing, span: request.span), draft: draft)
        // Saving an unchanged recurring Event can detach it or split its series.
        let saved = draft == existing ? existing : try store.apply(plan)
        let verified = try readBack(saved, expecting: draft, before: existing, action: "update")
        return writeReceipt("update", record: verified, before: existing, span: request.span)
    }

    public func delete(_ request: CalendarDeleteRequest) throws -> CalendarWriteOutput {
        try store.authorizationStatus().requireFullAccess()
        let resolver = OccurrenceResolver(store: store)
        let existing = try resolver.resolve(request.id)
        _ = try writableCalendar(for: existing, in: store.fetchCalendars())
        try store.deleteEvent(existing, span: request.span)
        do {
            guard try store.fetchCalendars().contains(where: { $0.id == existing.calendarId }),
                  try resolver.find(OccurrenceResolver.id(for: existing)) == nil else {
                throw unverifiedCalendarWrite("delete")
            }
        } catch {
            throw unverifiedCalendarWrite("delete")
        }
        return writeReceipt("delete", record: existing, before: existing, span: request.span)
    }

    private func validateClear(_ request: CalendarUpdateRequest) throws {
        let supplied: [CalendarClearField: Bool] = [
            .alarms: !request.alarms.isEmpty, .location: request.location != nil,
            .notes: request.notes != nil, .url: request.url != nil
        ]
        for field in CalendarClearField.allCases where request.clear.contains(field) && supplied[field] == true {
            let flag = field == .alarms ? "--alarm" : "--\(field.rawValue)"
            throw usageError("Do not combine \(flag) with --clear \(field.rawValue).")
        }
    }

    private func readBack(
        _ saved: CalendarEventRecord, expecting draft: CalendarEventRecord, before: CalendarEventRecord? = nil,
        action: String
    ) throws -> CalendarEventRecord {
        do {
            let persisted = try OccurrenceResolver(store: store).resolve(OccurrenceResolver.id(for: saved))
            var requested = Set(changes(from: before, to: draft).map(\.field))
            // A new series is checked as a typed rule below, which also covers the interval.
            if before == nil {
                requested.subtract(["repeat", "repeatUntil", "repeatCount"])
                if let rule = draft.recurrence, !matches(persisted.recurrence, rule) {
                    throw unverifiedCalendarWrite(action)
                }
            }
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

    private func matches(_ persisted: CalendarRecurrence?, _ requested: CalendarRecurrence) -> Bool {
        guard let persisted else { return false }
        return persisted.frequency == requested.frequency
            && persisted.interval == requested.interval
            && persisted.endDate.map(normalizedRepeatUntilDay) == requested.endDate.map(normalizedRepeatUntilDay)
            && persisted.occurrenceCount == requested.occurrenceCount
    }

    private func destination(title: String?, source: String?, inventory: [CalendarInfo]) throws -> CalendarInfo {
        guard source == nil || title != nil else { throw usageError("--source requires --calendar.") }
        guard let name = title ?? config?.defaultCalendar?.title else {
            throw SmithError(
                code: "calendar_required", message: "Specify --calendar or configure calendar.defaultCalendar.",
                exitCode: .usageError
            )
        }
        let sourceName = title == nil ? config?.defaultCalendar?.source : source
        let rule = CobbleCalendarSelectionRule(title: name, source: sourceName)
        let match = try CalendarSelection.resolve(rule, in: inventory)
        guard match.writable else { throw readOnlyCalendar(match.title) }
        return match
    }

    private func writableCalendar(for event: CalendarEventRecord, in inventory: [CalendarInfo]) throws -> CalendarInfo {
        guard let match = inventory.first(where: { $0.id == event.calendarId }) else {
            throw SmithError(
                code: "calendar_not_found", message: "The Event's Calendar was not found.", exitCode: .notFound
            )
        }
        guard match.writable else { throw readOnlyCalendar(match.title) }
        return match
    }
}

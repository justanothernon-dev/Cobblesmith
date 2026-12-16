import Foundation
import SmithCore
import SmithIdentity

/// Service facade implementing `cobble calendar` reads and writes over `CalendarStore`.
public struct CalendarService: Sendable {
    let store: any CalendarStore
    private let contactResolver: ContactResolver
    let config: CobbleCalendarConfig?
    let timeZone: TimeZone
    private let now: @Sendable () -> Date

    public init(
        store: (any CalendarStore)? = nil,
        contactResolver: ContactResolver = ContactResolver(),
        config: CobbleCalendarConfig? = nil,
        timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store ?? LiveEventKitCalendarStore(timeZone: timeZone)
        self.contactResolver = contactResolver
        self.config = config
        self.timeZone = timeZone
        self.now = now
    }

    public func calendars() throws -> CalendarPage<CalendarInfo> {
        try store.authorizationStatus().requireFullAccess()
        let inventory = try calendarInventory()
        return CalendarPage(extras: CalendarOutcomeExtras(), results: inventory)
    }

    /// Without a query the window defaults to today; with one, to six months either side of now.
    public func list(
        from startValue: String? = nil,
        to endValue: String? = nil,
        query: String? = nil,
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarPage<CalendarEventSummary> {
        if let query, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw usageError("Enter a non-blank --query.")
        }
        let instant = now()
        func bound(_ value: String) throws -> (date: Date, isLocalDay: Bool) {
            try CalendarReadWindow.parseBound(value, now: instant, in: calendar)
        }
        let start = try startValue.map { try bound($0).date }
            ?? (query == nil ? calendar.startOfDay(for: instant) : shift(.month, by: -6, from: instant))
        let end = try endValue.map(bound)
            ?? (query == nil
                ? (calendar.startOfDay(for: start), true)
                : (shift(.month, by: 6, from: instant), false))
        let window = try makeWindow(start: start, end: end)
        try validateReadSpan(from: window.start, to: window.end)
        return try page(window: window, options: options, query: query)
    }

    public func get(id: String) throws -> CalendarPage<CalendarEventDetail> {
        try store.authorizationStatus().requireFullAccess()
        let record = try OccurrenceResolver(store: store).resolve(id)
        let contacts = resolveAttendees(record.attendees)
        var warnings = contacts.warnings
        if contacts.access != .granted, record.attendees.contains(where: { $0.email != nil }) {
            warnings.append(
                "Contacts access is \(contacts.access.rawValue); attendees were not matched to Contacts."
            )
        }
        return CalendarPage(
            outcome: SmithOutcome(warnings: warnings), extras: CalendarOutcomeExtras(),
            results: [detail(record, attendees: contacts.attendees)]
        )
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private func makeWindow(start: Date, end: (date: Date, isLocalDay: Bool)) throws -> CalendarReadWindow {
        let bound = end.isLocalDay ? try calendar.startOfDay(for: shift(.day, by: 1, from: end.date)) : end.date
        return try CalendarReadWindow.explicit(start: start, end: bound, includesEnd: !end.isLocalDay)
    }

    private func validateReadSpan(from start: Date, to end: Date) throws {
        guard try end <= shift(.year, by: 4, from: start) else {
            throw usageError("Calendar reads may cover at most four years.")
        }
    }

    private func shift(_ component: Calendar.Component, by value: Int, from date: Date) throws -> Date {
        guard let shifted = calendar.date(byAdding: component, value: value, to: date) else {
            throw usageError("The requested Calendar date is outside the supported range.")
        }
        return shifted
    }

    private func calendarInventory() throws -> [CalendarInfo] {
        try store.fetchCalendars().sorted { ($0.title, $0.source, $0.id) < ($1.title, $1.source, $1.id) }
    }

    private func page(
        window: CalendarReadWindow, options: CalendarReadOptions, query: String?
    ) throws -> CalendarPage<CalendarEventSummary> {
        let limit = options.limit ?? 25
        guard limit >= 1 else { throw usageError("--limit must be at least 1.") }
        let cursor = try options.cursor.map(CalendarCursor.init(token:))
        try store.authorizationStatus().requireFullAccess()
        var selection = try CalendarSelection(
            inventory: calendarInventory(), configured: config?.calendars, options: options,
            window: window, calendar: calendar
        )
        var warnings = selection.failures.map(\.message)
        let loaded = loadEvents(for: selection.selected, in: window)
        let events = loaded.events
        warnings += loaded.warnings
        selection.failures += loaded.failures
        if loaded.readCount == 0, let failure = selection.failures.first(where: { $0.exitCode == .ambiguousTarget })
            ?? selection.failures.first {
            throw failure
        }

        let page = CalendarCursor.page(
            events.filter { window.contains($0) && Self.matches($0, query: query) },
            after: cursor, limit: options.all ? nil : limit
        )
        let skipped = selection.skipped + loaded.skipped
        return CalendarPage(
            outcome: SmithOutcome(nextCursor: try page.next?.token(), warnings: warnings),
            extras: CalendarOutcomeExtras(window: window.metadata(in: timeZone), calendarsSkipped: skipped),
            results: page.events.map { summary($0.event, id: $0.cursor.id, indexFields: options.indexFields) }
        )
    }

    private static func matches(_ event: CalendarEventRecord, query: String?) -> Bool {
        guard let query else { return true }
        func matchesText(_ text: String?) -> Bool { text?.localizedStandardContains(query) == true }
        return [event.title, event.location, event.notes, event.organizer?.name, event.organizer?.email]
            .contains(where: matchesText) || event.attendees.contains { matchesText($0.name) || matchesText($0.email) }
    }

    private func summary(_ event: CalendarEventRecord, id: String, indexFields: Bool) -> CalendarEventSummary {
        CalendarEventSummary(
            id: id, title: event.title,
            start: CalendarReadWindow.timestamp(event.startDate, in: timeZone),
            end: CalendarReadWindow.timestamp(event.endDate, in: timeZone),
            allDay: event.allDay, calendar: event.calendarTitle, source: event.source, location: event.location,
            isRecurring: event.canonicalOccurrenceStart != nil, attendeeCount: event.attendees.count,
            url: indexFields ? event.url : nil, notes: indexFields ? event.notes : nil
        )
    }

    private struct AttendeeResolution {
        let attendees: [CalendarParticipant]
        let access: ContactsAccessStatus
        var warnings: [String] = []
    }

    private func resolveAttendees(_ participants: [CalendarParticipant]) -> AttendeeResolution {
        let access = contactResolver.authorizationStatus()
        let handles = participants.compactMap(\.email)
        guard access == .granted, !handles.isEmpty else {
            return AttendeeResolution(attendees: participants, access: access)
        }
        do {
            let resolutions = try contactResolver.resolveHandles(handles)
            var matches = resolutions.makeIterator()
            let enriched = participants.map { participant in
                guard participant.email != nil, let contact = matches.next()?.contact else { return participant }
                return CalendarParticipant(
                    name: participant.name, email: participant.email, status: participant.status,
                    role: participant.role, isCurrentUser: participant.isCurrentUser,
                    contactId: contact.id, displayName: contact.displayName
                )
            }
            return AttendeeResolution(attendees: enriched, access: resolutions.first?.contactsAccess ?? access)
        } catch {
            return AttendeeResolution(
                attendees: participants, access: contactResolver.authorizationStatus(),
                warnings: ["Could not resolve attendees in Contacts."]
            )
        }
    }

    func detail(_ record: CalendarEventRecord, attendees: [CalendarParticipant]) -> CalendarEventDetail {
        CalendarEventDetail(
            id: OccurrenceResolver.id(for: record), title: record.title,
            start: CalendarReadWindow.timestamp(record.startDate, in: timeZone),
            end: CalendarReadWindow.timestamp(record.endDate, in: timeZone), allDay: record.allDay,
            calendar: record.calendarTitle, calendarId: record.calendarId, source: record.source,
            location: record.location, notes: record.notes, url: record.url,
            availability: record.availability?.nonDefaultValue,
            isRecurring: record.canonicalOccurrenceStart != nil,
            alarms: record.alarms, recurrence: record.recurrence,
            organizer: record.organizer, attendees: attendees
        )
    }
}

private extension CalendarService {
    struct LoadedEvents {
        var readCount = 0
        var events: [CalendarEventRecord] = []
        var warnings: [String] = []
        var failures: [SmithError] = []
        var skipped: [CalendarSkippedRef] = []
    }

    func loadEvents(for selected: [CalendarInfo], in window: CalendarReadWindow) -> LoadedEvents {
        guard !selected.isEmpty else { return LoadedEvents() }
        do {
            let events = try store.fetchEvents(
                from: window.start, to: window.queryEnd, calendarIDs: selected.map(\.id)
            )
            return LoadedEvents(readCount: selected.count, events: events)
        } catch {
            var loaded = LoadedEvents()
            for calendar in selected {
                do {
                    loaded.events += try store.fetchEvents(
                        from: window.start, to: window.queryEnd, calendarIDs: [calendar.id]
                    )
                    loaded.readCount += 1
                } catch {
                    let failure = error as? SmithError ?? SmithError(
                        code: "calendar_read_failed", message: "Could not load Events.",
                        exitCode: .runtimeOrUncertainFailure
                    )
                    loaded.warnings.append("\(calendar.title) (\(calendar.source)): \(failure.message)")
                    loaded.failures.append(failure)
                    loaded.skipped.append(CalendarSkippedRef(
                        title: calendar.title, source: calendar.source, reason: failure.message
                    ))
                }
            }
            return loaded
        }
    }
}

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
        store: any CalendarStore = LiveEventKitCalendarStore(),
        contactResolver: ContactResolver = ContactResolver(),
        config: CobbleCalendarConfig? = nil,
        timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.contactResolver = contactResolver
        self.config = config
        self.timeZone = timeZone
        self.now = now
    }

    public func calendars() throws -> CalendarReadOutput<CalendarInfo> {
        try store.authorizationStatus().requireFullAccess()
        let inventory = try calendarInventory()
        return CalendarReadOutput(
            meta: CalendarMeta(
                command: "calendar calendars", calendarsAccess: CalendarsAccessStatus.granted.rawValue,
                calendarsRead: inventory.map(\.coverage), complete: true
            ),
            results: inventory
        )
    }

    public func events(
        from startValue: String,
        to endValue: String,
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        let start = try CalendarReadWindow.parse(startValue, in: calendar).date
        let end = try CalendarReadWindow.parse(endValue, in: calendar)
        let window = try makeWindow(start: start, end: end)
        return try list("events", window: window, options: options)
    }

    public func today(
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        try list("today", window: dayWindow(from: 0, to: 1), options: options)
    }

    public func tomorrow(
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        try list("tomorrow", window: dayWindow(from: 1, to: 2), options: options)
    }

    public func week(
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        try list("week", window: dayWindow(from: 0, to: 7), options: options)
    }

    public func next(
        days: Int,
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        guard days >= 1 else { throw usageError("The number of days must be at least 1.") }
        return try list("next", window: dayWindow(from: 0, to: days), options: options)
    }

    public func past(
        days: Int,
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        guard days >= 1 else { throw usageError("The number of days must be at least 1.") }
        return try list("past", window: dayWindow(from: -days, to: 0), options: options)
    }

    public func search(
        query: String,
        from startValue: String? = nil,
        to endValue: String? = nil,
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw usageError("Enter a non-blank search query.")
        }
        let instant = now()
        let start = try startValue.map { try CalendarReadWindow.parse($0, in: calendar).date }
            ?? shift(.month, by: -6, from: instant)
        let end = try endValue.map { try CalendarReadWindow.parse($0, in: calendar) }
            ?? (shift(.month, by: 6, from: instant), false)
        let window = try makeWindow(start: start, end: end)
        let maximum = try shift(.year, by: 4, from: start)
        guard window.end <= maximum else {
            throw usageError("Search windows may cover at most four years.")
        }
        return try list("search", window: window, options: options, query: query)
    }

    public func get(id: String) throws -> CalendarReadOutput<CalendarEventDetail> {
        try store.authorizationStatus().requireFullAccess()
        let record = try OccurrenceResolver(store: store).resolve(id)
        let contacts = resolveAttendees(record.attendees)
        return CalendarReadOutput(
            meta: CalendarMeta(
                command: "calendar get", calendarsAccess: CalendarsAccessStatus.granted.rawValue,
                contactsAccess: contacts.access.rawValue, calendarsRead: [record.coverage], complete: true,
                warnings: contacts.warnings
            ),
            results: [detail(record, attendees: contacts.attendees)]
        )
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private func dayWindow(from start: Int, to end: Int) throws -> CalendarReadWindow {
        let today = calendar.startOfDay(for: now())
        return try CalendarReadWindow.explicit(
            start: calendar.startOfDay(for: shift(.day, by: start, from: today)),
            end: calendar.startOfDay(for: shift(.day, by: end, from: today)), includesEnd: false
        )
    }

    private func makeWindow(start: Date, end: (date: Date, isLocalDay: Bool)) throws -> CalendarReadWindow {
        let bound = end.isLocalDay ? try calendar.startOfDay(for: shift(.day, by: 1, from: end.date)) : end.date
        return try CalendarReadWindow.explicit(start: start, end: bound, includesEnd: !end.isLocalDay)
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

    private func list(
        _ command: String, window: CalendarReadWindow, options: CalendarReadOptions, query: String? = nil
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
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
        let read = loaded.read
        let events = loaded.events
        warnings += loaded.warnings
        selection.failures += loaded.failures
        if read.isEmpty, let failure = selection.failures.first(where: { $0.exitCode == .ambiguousTarget })
            ?? selection.failures.first {
            throw failure
        }

        let page = CalendarCursor.page(
            events.filter { window.contains($0) && Self.matches($0, query: query) },
            after: cursor, limit: options.all ? nil : limit
        )
        let complete = selection.failures.isEmpty
        return CalendarReadOutput(
            meta: CalendarMeta(
                command: "calendar \(command)", calendarsAccess: CalendarsAccessStatus.granted.rawValue,
                window: window.metadata(in: timeZone), calendarsRead: read, calendarsSkipped: selection.skipped,
                complete: complete, partial: !complete, warnings: warnings,
                nextCursor: try page.next?.token(), query: query
            ),
            results: page.events.map { summary($0.event, id: $0.cursor.id, includeNotes: options.includeNotes) },
            exitCode: complete ? .success : .runtimeOrUncertainFailure
        )
    }

    private static func matches(_ event: CalendarEventRecord, query: String?) -> Bool {
        guard let query else { return true }
        func matchesText(_ text: String?) -> Bool { text?.localizedStandardContains(query) == true }
        return [event.title, event.location, event.notes, event.organizer?.name, event.organizer?.email]
            .contains(where: matchesText) || event.attendees.contains { matchesText($0.name) || matchesText($0.email) }
    }

    private func summary(_ event: CalendarEventRecord, id: String? = nil, includeNotes: Bool) -> CalendarEventSummary {
        CalendarEventSummary(
            id: id ?? OccurrenceResolver.id(for: event), title: event.title,
            start: CalendarReadWindow.timestamp(event.startDate, in: timeZone),
            end: CalendarReadWindow.timestamp(event.endDate, in: timeZone),
            allDay: event.allDay, calendar: event.calendarTitle, calendarId: event.calendarId, source: event.source,
            location: event.location, availability: event.availability?.rawValue,
            isRecurring: event.canonicalOccurrenceStart != nil,
            attendeeCount: event.attendees.isEmpty ? nil : event.attendees.count, url: event.url,
            notes: includeNotes ? event.notes : nil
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
        let item = summary(record, includeNotes: true)
        return CalendarEventDetail(
            id: item.id, title: item.title, start: item.start, end: item.end, allDay: item.allDay,
            calendar: item.calendar, calendarId: item.calendarId, source: item.source,
            location: item.location, notes: item.notes, url: item.url, availability: item.availability,
            isRecurring: item.isRecurring, alarms: record.alarms, recurrence: record.recurrence,
            organizer: record.organizer, attendees: attendees
        )
    }
}

private extension CalendarService {
    struct LoadedEvents {
        var read: [CalendarSummaryRef] = []
        var events: [CalendarEventRecord] = []
        var warnings: [String] = []
        var failures: [SmithError] = []
    }

    func loadEvents(for selected: [CalendarInfo], in window: CalendarReadWindow) -> LoadedEvents {
        guard !selected.isEmpty else { return LoadedEvents() }
        do {
            let events = try store.fetchEvents(
                from: window.start, to: window.queryEnd, calendarIDs: selected.map(\.id)
            )
            return LoadedEvents(read: selected.map(\.coverage), events: events)
        } catch {
            var loaded = LoadedEvents()
            for calendar in selected {
                do {
                    loaded.events += try store.fetchEvents(
                        from: window.start, to: window.queryEnd, calendarIDs: [calendar.id]
                    )
                    loaded.read.append(calendar.coverage)
                } catch {
                    let failure = error as? SmithError ?? SmithError(
                        code: "calendar_read_failed", message: "Could not load Events.",
                        exitCode: .runtimeOrUncertainFailure
                    )
                    loaded.warnings.append("\(calendar.title) (\(calendar.source)): \(failure.message)")
                    loaded.failures.append(failure)
                }
            }
            return loaded
        }
    }
}

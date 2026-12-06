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

    public func calendars() throws -> CalendarPage<CalendarInfo> {
        try store.authorizationStatus().requireFullAccess()
        let inventory = try calendarInventory()
        return CalendarPage(extras: CalendarOutcomeExtras(), results: inventory)
    }

    public func events(
        from startValue: String,
        to endValue: String,
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarPage<CalendarEventSummary> {
        let start = try CalendarReadWindow.parse(startValue, in: calendar).date
        let end = try CalendarReadWindow.parse(endValue, in: calendar)
        let window = try makeWindow(start: start, end: end)
        return try list(window: window, options: options)
    }

    public func today(
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarPage<CalendarEventSummary> {
        try list(window: dayWindow(from: 0, to: 1), options: options)
    }

    public func tomorrow(
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarPage<CalendarEventSummary> {
        try list(window: dayWindow(from: 1, to: 2), options: options)
    }

    public func week(
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarPage<CalendarEventSummary> {
        try list(window: dayWindow(from: 0, to: 7), options: options)
    }

    public func next(
        days: Int,
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarPage<CalendarEventSummary> {
        guard days >= 1 else { throw usageError("The number of days must be at least 1.") }
        return try list(window: dayWindow(from: 0, to: days), options: options)
    }

    public func past(
        days: Int,
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarPage<CalendarEventSummary> {
        guard days >= 1 else { throw usageError("The number of days must be at least 1.") }
        return try list(window: dayWindow(from: -days, to: 0), options: options)
    }

    public func search(
        query: String,
        from startValue: String? = nil,
        to endValue: String? = nil,
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarPage<CalendarEventSummary> {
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
        return try list(window: window, options: options, query: query)
    }

    public func get(id: String, view: OutputView = .full) throws -> CalendarPage<CalendarEventDetail> {
        try store.authorizationStatus().requireFullAccess()
        let record = try OccurrenceResolver(store: store).resolve(id)
        let contacts = resolveAttendees(record.attendees)
        var warnings = contacts.warnings
        if contacts.access != .granted, record.attendees.contains(where: { $0.email != nil }) {
            warnings.append("Contacts access is \(contacts.access.rawValue); attendees were not matched to Contacts.")
        }
        return CalendarPage(
            outcome: SmithOutcome(warnings: warnings), extras: CalendarOutcomeExtras(),
            results: [detail(record, attendees: contacts.attendees, view: view)]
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
        window: CalendarReadWindow, options: CalendarReadOptions, query: String? = nil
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
        let skipped = selection.skipped + loaded.skipped
        let showRead = options.view == .full || !selection.failures.isEmpty
        return CalendarPage(
            outcome: SmithOutcome(nextCursor: try page.next?.token(), warnings: warnings),
            extras: CalendarOutcomeExtras(
                window: window.metadata(in: timeZone), calendarsSkipped: skipped, calendarsRead: showRead ? read : nil
            ),
            results: page.events.map { summary($0.event, id: $0.cursor.id, view: options.view) }
        )
    }

    private static func matches(_ event: CalendarEventRecord, query: String?) -> Bool {
        guard let query else { return true }
        func matchesText(_ text: String?) -> Bool { text?.localizedStandardContains(query) == true }
        return [event.title, event.location, event.notes, event.organizer?.name, event.organizer?.email]
            .contains(where: matchesText) || event.attendees.contains { matchesText($0.name) || matchesText($0.email) }
    }

    private func summary(_ event: CalendarEventRecord, id: String? = nil, view: OutputView) -> CalendarEventSummary {
        let full = view == .full
        return CalendarEventSummary(
            id: id ?? OccurrenceResolver.id(for: event), title: event.title,
            start: CalendarReadWindow.timestamp(event.startDate, in: timeZone),
            end: CalendarReadWindow.timestamp(event.endDate, in: timeZone),
            allDay: event.allDay, calendar: event.calendarTitle, calendarId: full ? event.calendarId : nil,
            source: event.source, location: event.location, availability: full ? event.availability?.rawValue : nil,
            isRecurring: event.canonicalOccurrenceStart != nil,
            attendeeCount: event.attendees.count, url: full ? event.url : nil, notes: full ? event.notes : nil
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

    func detail(
        _ record: CalendarEventRecord, attendees: [CalendarParticipant], view: OutputView = .full
    ) -> CalendarEventDetail {
        let full = view == .full
        return CalendarEventDetail(
            id: OccurrenceResolver.id(for: record), title: record.title,
            start: CalendarReadWindow.timestamp(record.startDate, in: timeZone),
            end: CalendarReadWindow.timestamp(record.endDate, in: timeZone), allDay: record.allDay,
            calendar: record.calendarTitle, calendarId: full ? record.calendarId : nil, source: record.source,
            location: record.location, notes: full ? record.notes : nil, url: full ? record.url : nil,
            availability: full ? record.availability?.rawValue : nil,
            isRecurring: record.canonicalOccurrenceStart != nil,
            alarms: full ? record.alarms : [], recurrence: full ? record.recurrence : nil,
            organizer: full ? record.organizer : nil, attendees: full ? attendees : []
        )
    }
}

private extension CalendarService {
    struct LoadedEvents {
        var read: [CalendarSummaryRef] = []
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
                    loaded.skipped.append(CalendarSkippedRef(
                        title: calendar.title, source: calendar.source, reason: failure.message
                    ))
                }
            }
            return loaded
        }
    }
}

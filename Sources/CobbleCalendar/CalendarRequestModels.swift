import Foundation
import SmithCore

/// Query and pagination options shared across `cobble calendar` read commands.
public struct CalendarReadOptions: Sendable, Equatable {
    public let calendars: [String]
    public let source: String?
    public let allCalendars: Bool
    public let limit: Int?
    public let cursor: String?
    public let all: Bool
    public let view: OutputView

    public init(
        calendars: [String] = [],
        source: String? = nil,
        allCalendars: Bool = false,
        limit: Int? = nil,
        cursor: String? = nil,
        all: Bool = false,
        view: OutputView = .summary
    ) {
        self.calendars = calendars
        self.source = source
        self.allCalendars = allCalendars
        self.limit = limit
        self.cursor = cursor
        self.all = all
        self.view = view
    }
}

/// Request payload for `cobble calendar create`.
public struct CalendarCreateRequest: Sendable, Equatable {
    public let title: String
    public let start: String
    public let end: String
    public let allDay: Bool
    public let calendar: String?
    public let source: String?
    public let location: String?
    public let notes: String?
    public let url: String?
    public let availability: CalendarAvailability?
    public let alarms: [String]
    public let repeatFrequency: CalendarRecurrenceFrequency?
    public let repeatUntil: String?
    public let repeatCount: Int?
    public let attendees: [String]
    public let dryRun: Bool

    public init(
        title: String,
        start: String,
        end: String,
        allDay: Bool = false,
        calendar: String? = nil,
        source: String? = nil,
        location: String? = nil,
        notes: String? = nil,
        url: String? = nil,
        availability: CalendarAvailability? = nil,
        alarms: [String] = [],
        repeatFrequency: CalendarRecurrenceFrequency? = nil,
        repeatUntil: String? = nil,
        repeatCount: Int? = nil,
        attendees: [String] = [],
        dryRun: Bool = false
    ) {
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.calendar = calendar
        self.source = source
        self.location = location
        self.notes = notes
        self.url = url
        self.availability = availability
        self.alarms = alarms
        self.repeatFrequency = repeatFrequency
        self.repeatUntil = repeatUntil
        self.repeatCount = repeatCount
        self.attendees = attendees
        self.dryRun = dryRun
    }
}

/// Request payload for `cobble calendar update <id>`.
public struct CalendarUpdateRequest: Sendable, Equatable {
    public let id: String
    public let span: CalendarSpan
    public let title: String?
    public let start: String?
    public let end: String?
    public let allDay: Bool?
    public let calendar: String?
    public let source: String?
    public let location: String?
    public let notes: String?
    public let url: String?
    public let availability: CalendarAvailability?
    public let alarms: [String]
    public let clearAlarms: Bool
    public let attendees: [String]
    public let dryRun: Bool

    public init(
        id: String,
        span: CalendarSpan = .this,
        title: String? = nil,
        start: String? = nil,
        end: String? = nil,
        allDay: Bool? = nil,
        calendar: String? = nil,
        source: String? = nil,
        location: String? = nil,
        notes: String? = nil,
        url: String? = nil,
        availability: CalendarAvailability? = nil,
        alarms: [String] = [],
        clearAlarms: Bool = false,
        attendees: [String] = [],
        dryRun: Bool = false
    ) {
        self.id = id
        self.span = span
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.calendar = calendar
        self.source = source
        self.location = location
        self.notes = notes
        self.url = url
        self.availability = availability
        self.alarms = alarms
        self.clearAlarms = clearAlarms
        self.attendees = attendees
        self.dryRun = dryRun
    }
}

/// Request payload for `cobble calendar delete <id>`.
public struct CalendarDeleteRequest: Sendable, Equatable {
    public let id: String
    public let span: CalendarSpan
    public let dryRun: Bool

    public init(id: String, span: CalendarSpan = .this, dryRun: Bool = false) {
        self.id = id
        self.span = span
        self.dryRun = dryRun
    }
}

/// Single field change previewed in a Calendar write `--dry-run`.
public struct CalendarFieldChange: Codable, Sendable, Equatable {
    public let field: String
    public let before: String?
    public let after: String?

    public init(field: String, before: String? = nil, after: String? = nil) {
        self.field = field
        self.before = before
        self.after = after
    }
}

/// Structured result returned by `create`, `update`, and `delete` (both dry-run and committed).
public struct CalendarWriteReceipt: Codable, Sendable, Equatable {
    public let action: String
    public let dryRun: Bool
    public let deleted: Bool?
    public let span: String?
    public let calendar: String
    public let calendarId: String
    public let source: String
    public let start: String?
    public let end: String?
    public let startWeekday: String?
    public let endWeekday: String?
    public let event: CalendarEventDetail?
    public let changes: [CalendarFieldChange]
    public let existingAttendees: [CalendarParticipant]

    public init(
        action: String,
        dryRun: Bool = false,
        deleted: Bool? = nil,
        span: String? = nil,
        calendar: String,
        calendarId: String,
        source: String,
        start: String? = nil,
        end: String? = nil,
        startWeekday: String? = nil,
        endWeekday: String? = nil,
        event: CalendarEventDetail? = nil,
        changes: [CalendarFieldChange] = [],
        existingAttendees: [CalendarParticipant] = []
    ) {
        self.action = action
        self.dryRun = dryRun
        self.deleted = deleted
        self.span = span
        self.calendar = calendar
        self.calendarId = calendarId
        self.source = source
        self.start = start
        self.end = end
        self.startWeekday = startWeekday
        self.endWeekday = endWeekday
        self.event = event
        self.changes = changes
        self.existingAttendees = existingAttendees
    }

    private enum CodingKeys: String, CodingKey {
        case action, dryRun, deleted, span, calendar, calendarId, source
        case start, end, startWeekday, endWeekday, event, changes, existingAttendees
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            action: try box.decode(String.self, forKey: .action),
            dryRun: try box.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false,
            deleted: try box.decodeIfPresent(Bool.self, forKey: .deleted),
            span: try box.decodeIfPresent(String.self, forKey: .span),
            calendar: try box.decode(String.self, forKey: .calendar),
            calendarId: try box.decode(String.self, forKey: .calendarId),
            source: try box.decode(String.self, forKey: .source),
            start: try box.decodeIfPresent(String.self, forKey: .start),
            end: try box.decodeIfPresent(String.self, forKey: .end),
            startWeekday: try box.decodeIfPresent(String.self, forKey: .startWeekday),
            endWeekday: try box.decodeIfPresent(String.self, forKey: .endWeekday),
            event: try box.decodeIfPresent(CalendarEventDetail.self, forKey: .event),
            changes: try box.decodeIfPresent([CalendarFieldChange].self, forKey: .changes) ?? [],
            existingAttendees: try box.decodeIfPresent([CalendarParticipant].self, forKey: .existingAttendees) ?? []
        )
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(action, forKey: .action)
        if dryRun { try box.encode(true, forKey: .dryRun) }
        try box.encodeIfPresent(deleted, forKey: .deleted)
        try box.encodeIfPresent(span, forKey: .span)
        try box.encode(calendar, forKey: .calendar)
        try box.encode(calendarId, forKey: .calendarId)
        try box.encode(source, forKey: .source)
        try box.encodeIfPresent(start, forKey: .start)
        try box.encodeIfPresent(end, forKey: .end)
        try box.encodeIfPresent(startWeekday, forKey: .startWeekday)
        try box.encodeIfPresent(endWeekday, forKey: .endWeekday)
        try box.encodeIfPresent(event, forKey: .event)
        if !changes.isEmpty { try box.encode(changes, forKey: .changes) }
        if !existingAttendees.isEmpty { try box.encode(existingAttendees, forKey: .existingAttendees) }
    }
}

/// Page produced by Calendar write operations.
public typealias CalendarWriteOutput = CalendarPage<CalendarWriteReceipt>

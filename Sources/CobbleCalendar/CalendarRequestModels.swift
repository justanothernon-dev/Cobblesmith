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
        attendees: [String] = []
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
        attendees: [String] = []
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
    }
}

/// Request payload for `cobble calendar delete <id>`.
public struct CalendarDeleteRequest: Sendable, Equatable {
    public let id: String
    public let span: CalendarSpan

    public init(id: String, span: CalendarSpan = .this) {
        self.id = id
        self.span = span
    }
}

/// Single field change reported in a Calendar Write Receipt.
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

/// Structured result returned by `create`, `update`, and `delete`.
/// `end` is exclusive: an all-day Event ends at the midnight after its last day.
public struct CalendarWriteReceipt: Encodable, Sendable, Equatable {
    public let action: String
    public let id: String
    public let title: String
    /// Original scheduled start of a recurring or detached Occurrence.
    public let occurrenceDate: String?
    public let deleted: Bool?
    public let span: String?
    public let calendar: String
    public let calendarId: String
    public let source: String
    public let start: String
    public let end: String
    public let startWeekday: String
    public let endWeekday: String
    public let event: CalendarEventDetail?
    public let changes: [CalendarFieldChange]
    public let existingAttendees: [CalendarParticipant]

    public init(
        action: String,
        id: String,
        title: String,
        occurrenceDate: String? = nil,
        deleted: Bool? = nil,
        span: String? = nil,
        calendar: String,
        calendarId: String,
        source: String,
        start: String,
        end: String,
        startWeekday: String,
        endWeekday: String,
        event: CalendarEventDetail? = nil,
        changes: [CalendarFieldChange] = [],
        existingAttendees: [CalendarParticipant] = []
    ) {
        self.action = action
        self.id = id
        self.title = title
        self.occurrenceDate = occurrenceDate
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
        case action, id, title, occurrenceDate, deleted, span, calendar, calendarId, source
        case start, end, startWeekday, endWeekday, event, changes, existingAttendees
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(action, forKey: .action)
        try box.encode(id, forKey: .id)
        try box.encode(title, forKey: .title)
        try box.encodeIfPresent(occurrenceDate, forKey: .occurrenceDate)
        try box.encodeIfPresent(deleted, forKey: .deleted)
        try box.encodeIfPresent(span, forKey: .span)
        try box.encode(calendar, forKey: .calendar)
        try box.encode(calendarId, forKey: .calendarId)
        try box.encode(source, forKey: .source)
        try box.encode(start, forKey: .start)
        try box.encode(end, forKey: .end)
        try box.encode(startWeekday, forKey: .startWeekday)
        try box.encode(endWeekday, forKey: .endWeekday)
        try box.encodeIfPresent(event, forKey: .event)
        if !changes.isEmpty { try box.encode(changes, forKey: .changes) }
        if !existingAttendees.isEmpty { try box.encode(existingAttendees, forKey: .existingAttendees) }
    }
}

/// Page produced by Calendar write operations.
public typealias CalendarWriteOutput = CalendarPage<CalendarWriteReceipt>

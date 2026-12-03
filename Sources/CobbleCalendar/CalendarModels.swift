import Foundation
import SmithCore

/// Recurrence cadence supported by `cobble calendar create`.
public enum CalendarRecurrenceFrequency: String, Codable, Sendable, Equatable, CaseIterable {
    case daily
    case weekly
    case monthly
    case yearly
}

/// Availability value supported by native Calendar Events.
public enum CalendarAvailability: String, Codable, Sendable, Equatable, CaseIterable {
    case busy
    case free
    case tentative
    case unavailable
}

/// Span for recurring Occurrence edits and deletions (`this` by default).
public enum CalendarSpan: String, Codable, Sendable, Equatable, CaseIterable {
    case this
    case future
}

/// Metadata for a readable Calendar inside a Calendar Source.
public struct CalendarInfo: Codable, Sendable, Equatable, Identifiable, SmithJSONModel {
    public static let preservedEmptyArrayKeys: Set<String> = ["calendarsRead", "calendarsSkipped"]
    public let id: String
    public let title: String
    public let source: String
    public let sourceIdentifier: String?
    public let writable: Bool
    public let type: String
    public let colorHex: String?
    public let isDefault: Bool

    public init(
        id: String,
        title: String,
        source: String,
        writable: Bool = true,
        type: String = "caldav",
        colorHex: String? = nil,
        isDefault: Bool = false,
        sourceIdentifier: String? = nil
    ) {
        self.id = id
        self.title = title
        self.source = source
        self.sourceIdentifier = sourceIdentifier
        self.writable = writable
        self.type = type
        self.colorHex = colorHex
        self.isDefault = isDefault
    }
}

/// Compact Calendar reference reported in `meta.calendarsRead`.
public struct CalendarSummaryRef: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let source: String

    public init(id: String, title: String, source: String) {
        self.id = id
        self.title = title
        self.source = source
    }
}

/// Skipped Calendar rule reported in `meta.calendarsSkipped`.
public struct CalendarSkippedRef: Codable, Sendable, Equatable {
    public let title: String
    public let source: String?
    public let reason: String

    public init(title: String, source: String? = nil, reason: String) {
        self.title = title
        self.source = source
        self.reason = reason
    }
}

/// Searched or queried window reported in `meta.window`.
public struct CalendarWindowMeta: Codable, Sendable, Equatable {
    public let from: String
    public let end: String

    private enum CodingKeys: String, CodingKey {
        case from
        case end = "to"
    }

    public init(from: String, to end: String) {
        self.from = from
        self.end = end
    }
}

/// Response metadata emitted by `cobble calendar` subcommands.
public struct CalendarMeta: Codable, Sendable, Equatable, SmithJSONModel {
    public static let preservedFalseKeys: Set<String> = ["complete", "writable", "deleted"]
    public let command: String
    public let version: String?
    public let commit: String?
    public let calendarsAccess: String?
    public let contactsAccess: String?
    public let window: CalendarWindowMeta?
    public let calendarsRead: [CalendarSummaryRef]
    public let calendarsSkipped: [CalendarSkippedRef]
    public let complete: Bool?
    public let partial: Bool
    public let warnings: [String]
    public let nextCursor: String?
    public let query: String?
    public let dryRun: Bool

    public init(
        command: String,
        version: String? = SmithCore.version,
        commit: String? = SmithCore.buildCommit,
        calendarsAccess: String? = nil,
        contactsAccess: String? = nil,
        window: CalendarWindowMeta? = nil,
        calendarsRead: [CalendarSummaryRef] = [],
        calendarsSkipped: [CalendarSkippedRef] = [],
        complete: Bool? = nil,
        partial: Bool = false,
        warnings: [String] = [],
        nextCursor: String? = nil,
        query: String? = nil,
        dryRun: Bool = false
    ) {
        self.command = command
        self.version = version
        self.commit = commit
        self.calendarsAccess = calendarsAccess
        self.contactsAccess = contactsAccess
        self.window = window
        self.calendarsRead = calendarsRead
        self.calendarsSkipped = calendarsSkipped
        self.complete = complete
        self.partial = partial
        self.warnings = warnings
        self.nextCursor = nextCursor
        self.query = query
        self.dryRun = dryRun
    }
}

/// Alarm attached to a Calendar Event, reported relative to the start and with its absolute time when set.
public struct CalendarAlarm: Codable, Sendable, Equatable {
    public let relativeOffsetSeconds: Int
    public let label: String
    public let absoluteDate: String?

    public init(relativeOffsetSeconds: Int, label: String, absoluteDate: String? = nil) {
        self.relativeOffsetSeconds = relativeOffsetSeconds
        self.label = label
        self.absoluteDate = absoluteDate
    }
}

/// Recurrence summary for a recurring Event.
public struct CalendarRecurrence: Codable, Sendable, Equatable {
    public let frequency: CalendarRecurrenceFrequency
    public let interval: Int
    public let endDate: String?
    public let occurrenceCount: Int?

    public init(
        frequency: CalendarRecurrenceFrequency,
        interval: Int = 1,
        endDate: String? = nil,
        occurrenceCount: Int? = nil
    ) {
        self.frequency = frequency
        self.interval = interval
        self.endDate = endDate
        self.occurrenceCount = occurrenceCount
    }
}

/// Organizer or attendee on an Event, optionally enriched via Contact Resolution.
public struct CalendarParticipant: Codable, Sendable, Equatable {
    public let name: String?
    public let email: String?
    public let status: String?
    public let role: String?
    public let isCurrentUser: Bool
    public let contactId: String?
    public let displayName: String?

    public init(
        name: String? = nil,
        email: String? = nil,
        status: String? = nil,
        role: String? = nil,
        isCurrentUser: Bool = false,
        contactId: String? = nil,
        displayName: String? = nil
    ) {
        self.name = name
        self.email = email
        self.status = status
        self.role = role
        self.isCurrentUser = isCurrentUser
        self.contactId = contactId
        self.displayName = displayName
    }
}

/// Raw Event or Occurrence record returned by `CalendarStore`.
public struct CalendarEventRecord: Codable, Sendable, Equatable {
    public let eventIdentifier: String
    public let externalIdentifier: String?
    public internal(set) var title: String
    public internal(set) var startDate: Date
    public internal(set) var endDate: Date
    public let occurrenceDate: Date?
    public let isDetached: Bool
    public internal(set) var allDay: Bool
    public internal(set) var calendarId: String
    public internal(set) var calendarTitle: String
    public internal(set) var source: String
    public internal(set) var location: String?
    public internal(set) var notes: String?
    public internal(set) var url: String?
    public internal(set) var availability: CalendarAvailability?
    public let isRecurring: Bool
    public internal(set) var alarms: [CalendarAlarm]
    public let recurrence: CalendarRecurrence?
    public let organizer: CalendarParticipant?
    public let attendees: [CalendarParticipant]

    public init(
        eventIdentifier: String,
        externalIdentifier: String? = nil,
        title: String,
        startDate: Date,
        endDate: Date,
        occurrenceDate: Date? = nil,
        isDetached: Bool = false,
        allDay: Bool = false,
        calendarId: String,
        calendarTitle: String,
        source: String,
        location: String? = nil,
        notes: String? = nil,
        url: String? = nil,
        availability: CalendarAvailability? = .busy,
        isRecurring: Bool = false,
        alarms: [CalendarAlarm] = [],
        recurrence: CalendarRecurrence? = nil,
        organizer: CalendarParticipant? = nil,
        attendees: [CalendarParticipant] = []
    ) {
        self.eventIdentifier = eventIdentifier
        self.externalIdentifier = externalIdentifier
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.occurrenceDate = occurrenceDate
        self.isDetached = isDetached
        self.allDay = allDay
        self.calendarId = calendarId
        self.calendarTitle = calendarTitle
        self.source = source
        self.location = location
        self.notes = notes
        self.url = url
        self.availability = availability
        self.isRecurring = isRecurring
        self.alarms = alarms
        self.recurrence = recurrence
        self.organizer = organizer
        self.attendees = attendees
    }
}

/// Compact Event record returned by list and search commands.
public struct CalendarEventSummary: Codable, Sendable, Equatable, Identifiable, SmithJSONModel {
    public static let preservedEmptyArrayKeys: Set<String> = ["calendarsRead", "calendarsSkipped"]
    public let id: String
    public let title: String
    public let start: String
    public let end: String
    public let allDay: Bool
    public let calendar: String
    public let calendarId: String
    public let source: String
    public let location: String?
    public let availability: String?
    public let isRecurring: Bool
    public let attendeeCount: Int?
    public let url: String?
    public let notes: String?

    public init(
        id: String,
        title: String,
        start: String,
        end: String,
        allDay: Bool = false,
        calendar: String,
        calendarId: String,
        source: String,
        location: String? = nil,
        availability: String? = nil,
        isRecurring: Bool = false,
        attendeeCount: Int? = nil,
        url: String? = nil,
        notes: String? = nil
    ) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.calendar = calendar
        self.calendarId = calendarId
        self.source = source
        self.location = location
        self.availability = availability
        self.isRecurring = isRecurring
        self.attendeeCount = attendeeCount
        self.url = url
        self.notes = notes
    }
}

/// Full Event record returned by `cobble calendar get <id>` and verified writes.
public struct CalendarEventDetail: Codable, Sendable, Equatable, Identifiable, SmithJSONModel {
    public static let preservedEmptyArrayKeys: Set<String> = ["calendarsRead", "calendarsSkipped"]
    public let id: String
    public let title: String
    public let start: String
    public let end: String
    public let allDay: Bool
    public let calendar: String
    public let calendarId: String
    public let source: String
    public let location: String?
    public let notes: String?
    public let url: String?
    public let availability: String?
    public let isRecurring: Bool
    public let alarms: [CalendarAlarm]
    public let recurrence: CalendarRecurrence?
    public let organizer: CalendarParticipant?
    public let attendees: [CalendarParticipant]

    public init(
        id: String,
        title: String,
        start: String,
        end: String,
        allDay: Bool = false,
        calendar: String,
        calendarId: String,
        source: String,
        location: String? = nil,
        notes: String? = nil,
        url: String? = nil,
        availability: String? = nil,
        isRecurring: Bool = false,
        alarms: [CalendarAlarm] = [],
        recurrence: CalendarRecurrence? = nil,
        organizer: CalendarParticipant? = nil,
        attendees: [CalendarParticipant] = []
    ) {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.allDay = allDay
        self.calendar = calendar
        self.calendarId = calendarId
        self.source = source
        self.location = location
        self.notes = notes
        self.url = url
        self.availability = availability
        self.isRecurring = isRecurring
        self.alarms = alarms
        self.recurrence = recurrence
        self.organizer = organizer
        self.attendees = attendees
    }
}

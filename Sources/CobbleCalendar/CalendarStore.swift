import Foundation
import SmithCore

/// Store-level mutation payload used by `CalendarService` when creating an Event.
public struct CalendarStoreCreateInput: Sendable, Equatable {
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let allDay: Bool
    public let calendarId: String
    public let location: String?
    public let notes: String?
    public let url: String?
    public let availability: CalendarAvailability?
    public let alarms: [CalendarAlarm]
    public let recurrence: CalendarRecurrence?

    public init(
        title: String,
        startDate: Date,
        endDate: Date,
        allDay: Bool,
        calendarId: String,
        location: String? = nil,
        notes: String? = nil,
        url: String? = nil,
        availability: CalendarAvailability? = nil,
        alarms: [CalendarAlarm] = [],
        recurrence: CalendarRecurrence? = nil
    ) {
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.allDay = allDay
        self.calendarId = calendarId
        self.location = location
        self.notes = notes
        self.url = url
        self.availability = availability
        self.alarms = alarms
        self.recurrence = recurrence
    }
}

/// Store-level mutation payload used by `CalendarService` when updating an Event or Occurrence.
public struct CalendarStoreUpdateInput: Sendable, Equatable {
    public let target: CalendarEventRecord
    public let span: CalendarSpan
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let allDay: Bool
    public let calendarId: String
    public let location: String?
    public let notes: String?
    public let url: String?
    public let availability: CalendarAvailability?
    public let alarms: [CalendarAlarm]

    public init(
        target: CalendarEventRecord,
        span: CalendarSpan,
        title: String,
        startDate: Date,
        endDate: Date,
        allDay: Bool,
        calendarId: String,
        location: String? = nil,
        notes: String? = nil,
        url: String? = nil,
        availability: CalendarAvailability? = nil,
        alarms: [CalendarAlarm] = []
    ) {
        self.target = target
        self.span = span
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.allDay = allDay
        self.calendarId = calendarId
        self.location = location
        self.notes = notes
        self.url = url
        self.availability = availability
        self.alarms = alarms
    }
}

/// Single boundary seam abstracting Apple EventKit for production and fixture tests.
public protocol CalendarStore: Sendable {
    func authorizationStatus() -> CalendarsAccessStatus
    func fetchCalendars() throws -> [CalendarInfo]
    func fetchEvents(from startDate: Date, to endDate: Date, calendarIDs: [String]) throws -> [CalendarEventRecord]
    func fetchEventCandidates(eventIdentifier: String, occurrenceDate: Date?) throws -> [CalendarEventRecord]
    func createEvent(_ input: CalendarStoreCreateInput) throws -> CalendarEventRecord
    func updateEvent(_ input: CalendarStoreUpdateInput) throws -> CalendarEventRecord
    func deleteEvent(_ target: CalendarEventRecord, span: CalendarSpan) throws
}

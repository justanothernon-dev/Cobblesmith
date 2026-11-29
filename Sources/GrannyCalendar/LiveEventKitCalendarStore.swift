import Foundation
import GrannyCore

/// Live Apple EventKit store adapter.
public struct LiveEventKitCalendarStore: CalendarStore {
    public init() {}

    public func authorizationStatus() -> CalendarsAccessStatus {
        .notDetermined
    }

    public func fetchCalendars() throws -> [CalendarInfo] {
        throw GrannyError(code: "not_implemented", message: "LiveEventKitCalendarStore not yet implemented.")
    }

    public func fetchEvents(
        from startDate: Date,
        to endDate: Date,
        calendarIDs: [String]
    ) throws -> [CalendarEventRecord] {
        throw GrannyError(code: "not_implemented", message: "LiveEventKitCalendarStore not yet implemented.")
    }

    public func fetchEventCandidates(eventIdentifier: String, occurrenceDate: Date?) throws -> [CalendarEventRecord] {
        throw GrannyError(code: "not_implemented", message: "LiveEventKitCalendarStore not yet implemented.")
    }

    public func createEvent(_ input: CalendarStoreCreateInput) throws -> CalendarEventRecord {
        throw GrannyError(code: "not_implemented", message: "LiveEventKitCalendarStore not yet implemented.")
    }

    public func updateEvent(_ input: CalendarStoreUpdateInput) throws -> CalendarEventRecord {
        throw GrannyError(code: "not_implemented", message: "LiveEventKitCalendarStore not yet implemented.")
    }

    public func deleteEvent(_ target: CalendarEventRecord, span: CalendarSpan) throws {
        throw GrannyError(code: "not_implemented", message: "LiveEventKitCalendarStore not yet implemented.")
    }
}

import Foundation
import SmithCore

/// One Event write: the complete Event to persist, and whether it creates or updates.
public struct CalendarMutationPlan: Sendable, Equatable {
    public enum Operation: Sendable, Equatable {
        case create
        /// `target` is the snapshot the change was drafted from.
        case update(target: CalendarEventRecord, span: CalendarSpan)
    }

    public let operation: Operation
    public let draft: CalendarEventRecord

    public init(operation: Operation, draft: CalendarEventRecord) {
        self.operation = operation
        self.draft = draft
    }
}

/// Single boundary seam abstracting Apple EventKit for production and fixture tests.
public protocol CalendarStore: Sendable {
    func authorizationStatus() -> CalendarsAccessStatus
    func fetchCalendars() throws -> [CalendarInfo]
    func fetchEvents(from startDate: Date, to endDate: Date, calendarIDs: [String]) throws -> [CalendarEventRecord]
    func fetchEventCandidates(eventIdentifier: String, occurrenceDate: Date?) throws -> [CalendarEventRecord]
    func apply(_ plan: CalendarMutationPlan) throws -> CalendarEventRecord
    func deleteEvent(_ target: CalendarEventRecord, span: CalendarSpan) throws
}

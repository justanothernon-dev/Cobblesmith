import Foundation
import GrannyCore

/// Service facade implementing `granny calendar` reads and writes over `CalendarStore`.
public struct CalendarService: Sendable {
    private let store: any CalendarStore
    private let contactResolver: ContactResolver
    private let config: GrannyCalendarConfig?
    private let timeZone: TimeZone
    private let now: @Sendable () -> Date

    public init(
        store: any CalendarStore = LiveEventKitCalendarStore(),
        contactResolver: ContactResolver = ContactResolver(),
        config: GrannyCalendarConfig? = nil,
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
        throw GrannyError(code: "not_implemented", message: "CalendarService.calendars not yet implemented.")
    }

    public func events(
        from startValue: String,
        to endValue: String,
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        throw GrannyError(code: "not_implemented", message: "CalendarService.events not yet implemented.")
    }

    public func today(
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        throw GrannyError(code: "not_implemented", message: "CalendarService.today not yet implemented.")
    }

    public func tomorrow(
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        throw GrannyError(code: "not_implemented", message: "CalendarService.tomorrow not yet implemented.")
    }

    public func week(
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        throw GrannyError(code: "not_implemented", message: "CalendarService.week not yet implemented.")
    }

    public func next(
        days: Int,
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        throw GrannyError(code: "not_implemented", message: "CalendarService.next not yet implemented.")
    }

    public func past(
        days: Int,
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        throw GrannyError(code: "not_implemented", message: "CalendarService.past not yet implemented.")
    }

    public func search(
        query: String,
        from startValue: String? = nil,
        to endValue: String? = nil,
        options: CalendarReadOptions = CalendarReadOptions()
    ) throws -> CalendarReadOutput<CalendarEventSummary> {
        throw GrannyError(code: "not_implemented", message: "CalendarService.search not yet implemented.")
    }

    public func get(id: String) throws -> CalendarReadOutput<CalendarEventDetail> {
        throw GrannyError(code: "not_implemented", message: "CalendarService.get not yet implemented.")
    }

    public func create(_ request: CalendarCreateRequest) throws -> CalendarWriteOutput {
        throw GrannyError(code: "not_implemented", message: "CalendarService.create not yet implemented.")
    }

    public func update(_ request: CalendarUpdateRequest) throws -> CalendarWriteOutput {
        throw GrannyError(code: "not_implemented", message: "CalendarService.update not yet implemented.")
    }

    public func delete(_ request: CalendarDeleteRequest) throws -> CalendarWriteOutput {
        throw GrannyError(code: "not_implemented", message: "CalendarService.delete not yet implemented.")
    }
}

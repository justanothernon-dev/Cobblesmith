import ArgumentParser
import CobbleCalendar

extension CalendarSpan: ExpressibleByArgument {}
extension CalendarRecurrenceFrequency: ExpressibleByArgument {}
extension CalendarClearField: ExpressibleByArgument {}

extension CalendarCLI {
    struct WriteFields: ParsableArguments {
        @Option(help: "Destination Calendar title.") var calendar: String?
        @Option(help: "Calendar Source for the destination Calendar.") var source: String?
        @Option(help: "Event location.") var location: String?
        @Option(help: "Event notes.") var notes: String?
        @Option(help: "Event URL.") var url: String?
        @Option(parsing: .unconditionalSingleValue, help: "Repeatable duration before the start, such as 15m or 1h.")
        var alarm: [String] = []    }

    struct Create: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Create a Calendar Event.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .calendar(self, writes: true, execute) }
        @OptionGroup var fields: WriteFields
        @Option(help: "Event title.") var title: String
        @Option(help: "ISO-8601 timestamp, or local date with --all-day.") var start: String
        @Option(help: "ISO-8601 timestamp, or inclusive local date with --all-day.") var end: String
        @Flag(help: "Create an all-day Event.") var allDay = false
        @Option(name: .customLong("repeat"), help: "Recurrence frequency.") var frequency: CalendarRecurrenceFrequency?
        @Option(help: "Last local date included in the recurrence.") var repeatUntil: String?
        @Option(help: "Total number of Occurrences.") var repeatCount: Int?

        func execute(_ service: CalendarService) throws -> CalendarWriteOutput {
            try service.create(CalendarCreateRequest(
                title: title, start: start, end: end, allDay: allDay, calendar: fields.calendar, source: fields.source,
                location: fields.location, notes: fields.notes, url: fields.url,
                alarms: fields.alarm, repeatFrequency: frequency, repeatUntil: repeatUntil, repeatCount: repeatCount
            ))
        }
    }

    struct Update: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Update a Calendar Event or Occurrence.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .calendar(self, writes: true, execute) }
        @OptionGroup var fields: WriteFields
        @Argument(help: "Event or Occurrence ID from Calendar results.") var id: String
        @Option(help: "Updated title.") var title: String?
        @Option(help: "New start timestamp or all-day local date.") var start: String?
        @Option(help: "New end timestamp or inclusive all-day local date.") var end: String?
        @Flag(inversion: .prefixedNo, help: "Set or unset the all-day flag.") var allDay: Bool?
        @Option(parsing: .unconditionalSingleValue, help: "Repeatable field to empty: alarms, location, notes, or url.")
        var clear: [CalendarClearField] = []
        @Option(help: "Apply to this Occurrence or this and future Occurrences.") var span: CalendarSpan = .this

        func execute(_ service: CalendarService) throws -> CalendarWriteOutput {
            try service.update(CalendarUpdateRequest(
                id: id, span: span, title: title, start: start, end: end, allDay: allDay,
                calendar: fields.calendar, source: fields.source, location: fields.location, notes: fields.notes,
                url: fields.url, alarms: fields.alarm, clear: Set(clear)
            ))
        }
    }

    struct Delete: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Delete a Calendar Event or Occurrence.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .calendar(self, writes: true, execute) }
        @Argument(help: "Event or Occurrence ID from Calendar results.") var id: String
        @Option(help: "Apply to this Occurrence or this and future Occurrences.") var span: CalendarSpan = .this

        func execute(_ service: CalendarService) throws -> CalendarWriteOutput {
            try service.delete(CalendarDeleteRequest(id: id, span: span))
        }
    }
}

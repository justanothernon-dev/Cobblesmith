import ArgumentParser
import Foundation
import GrannyCalendar
import GrannyCore

struct CalendarCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "calendar",
        abstract: "Read and manage Apple Calendar Events as JSON.",
        subcommands: [
            Calendars.self, Events.self, Today.self, Tomorrow.self, Week.self,
            Next.self, Past.self, Search.self, Get.self, Create.self, Update.self, Delete.self
        ]
    )

    struct Filters: ParsableArguments {
        @Option(name: .customLong("calendar"), help: "Calendar title. Repeat to select more than one Calendar.")
        var calendars: [String] = []

        @Option(help: "Calendar Source for the specified Calendar titles.")
        var source: String?

        @Flag(help: "Read every Calendar, overriding configured Calendar rules.")
        var allCalendars = false

        @Flag(name: .customLong("notes"), help: "Include Event notes.")
        var includeNotes = false

        @Option(help: "Maximum Events per page (default: 25).")
        var limit: Int?

        @Option(help: "Resume from meta.nextCursor.")
        var cursor: String?

        @Flag(help: "Return all remaining Events in one page.")
        var all = false

        var readOptions: CalendarReadOptions {
            CalendarReadOptions(
                calendars: calendars, source: source, allCalendars: allCalendars, includeNotes: includeNotes,
                limit: limit, cursor: cursor, all: all
            )
        }
    }

    struct Calendars: CalendarCommand {
        static let configuration = CommandConfiguration(abstract: "List readable Calendars and Calendar Sources.")
        @OptionGroup var options: GrannyOptions

        func execute(_ service: CalendarService) throws -> CalendarReadOutput<CalendarInfo> {
            try service.calendars()
        }
    }

    struct Events: CalendarCommand {
        static let configuration = CommandConfiguration(abstract: "List Events in an explicit date range.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var filters: Filters
        @Option(help: "Start date or ISO-8601 timestamp.")
        var from: String
        @Option(name: .customLong("to"), help: "Inclusive local end date or ISO-8601 timestamp.")
        var end: String

        func execute(_ service: CalendarService) throws -> CalendarReadOutput<CalendarEventSummary> {
            try service.events(from: from, to: end, options: filters.readOptions)
        }
    }

    struct Today: CalendarCommand {
        static let configuration = CommandConfiguration(abstract: "List today's Events.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var filters: Filters

        func execute(_ service: CalendarService) throws -> CalendarReadOutput<CalendarEventSummary> {
            try service.today(options: filters.readOptions)
        }
    }

    struct Tomorrow: CalendarCommand {
        static let configuration = CommandConfiguration(abstract: "List tomorrow's Events.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var filters: Filters

        func execute(_ service: CalendarService) throws -> CalendarReadOutput<CalendarEventSummary> {
            try service.tomorrow(options: filters.readOptions)
        }
    }

    struct Week: CalendarCommand {
        static let configuration = CommandConfiguration(abstract: "List Events for seven days starting today.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var filters: Filters

        func execute(_ service: CalendarService) throws -> CalendarReadOutput<CalendarEventSummary> {
            try service.week(options: filters.readOptions)
        }
    }

    struct Next: CalendarCommand {
        static let configuration = CommandConfiguration(abstract: "List Events for a number of days starting today.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var filters: Filters
        @Argument(help: "Number of days including today.")
        var days: Int

        func execute(_ service: CalendarService) throws -> CalendarReadOutput<CalendarEventSummary> {
            try service.next(days: days, options: filters.readOptions)
        }
    }

    struct Past: CalendarCommand {
        static let configuration = CommandConfiguration(abstract: "List Events for a number of days before today.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var filters: Filters
        @Argument(help: "Number of days before today.")
        var days: Int

        func execute(_ service: CalendarService) throws -> CalendarReadOutput<CalendarEventSummary> {
            try service.past(days: days, options: filters.readOptions)
        }
    }

    struct Search: CalendarCommand {
        static let configuration = CommandConfiguration(abstract: "Find Events by title, location, or notes.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var filters: Filters
        @Argument(help: "Text to find.")
        var query: String
        @Option(help: "Start date or ISO-8601 timestamp (default: six months ago).")
        var from: String?
        @Option(name: .customLong("to"), help: "End date or ISO-8601 timestamp (default: six months ahead).")
        var end: String?

        func execute(_ service: CalendarService) throws -> CalendarReadOutput<CalendarEventSummary> {
            try service.search(query: query, from: from, to: end, options: filters.readOptions)
        }
    }

    struct Get: CalendarCommand {
        static let configuration = CommandConfiguration(abstract: "Read full Event details.")
        @OptionGroup var options: GrannyOptions
        @Argument(help: "Event or Occurrence ID from Calendar results.")
        var id: String

        func execute(_ service: CalendarService) throws -> CalendarReadOutput<CalendarEventDetail> {
            try service.get(id: id)
        }
    }
}

protocol CalendarCommand: GrannyCommand {
    associatedtype Item: Codable & Sendable & Equatable
    func execute(_ service: CalendarService) throws -> CalendarReadOutput<Item>
}

extension CalendarCommand {
    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) throws -> PermissionHostOneShotResult {
        let config = try GrannyConfigLoader.load()
        let result: CalendarReadOutput<Item>
        do {
            result = try execute(CalendarService(config: config.calendar))
        } catch let error as GrannyError where error.code == "calendar_write_unverified" {
            let json = try GrannyJSON.encodeToString(
                GrannyErrorEnvelope(error: error), preservingFalseFor: ["retrySafe"]
            )
            return PermissionHostOneShotResult(
                exitCode: error.exitCode.rawValue, stdout: Data((json + "\n").utf8), stderr: Data()
            )
        }
        let envelope = GrannyEnvelope(meta: result.meta, results: result.results)
        let json = try GrannyJSON.encodeToString(
            envelope, preservingFalseFor: ["complete", "writable", "deleted"],
            preservingEmptyArraysFor: Item.self == CalendarWriteReceipt.self
                ? [] : ["calendarsRead", "calendarsSkipped"]
        )
        return PermissionHostOneShotResult(exitCode: result.exitCode.rawValue, stdout: Data((json + "\n").utf8),
                                           stderr: Data())
    }
}

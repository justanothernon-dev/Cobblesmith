import ArgumentParser
import Foundation
import CobbleCalendar
import SmithCore
import SmithIdentity

struct CalendarCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "calendar",
        abstract: "Read and manage Apple Calendar Events as JSON.",
        subcommands: [
            Calendars.self, Events.self, Search.self, Get.self, Create.self, Update.self, Delete.self
        ]
    )

    struct Filters: ParsableArguments {
        static let defaultView: OutputView = .summary

        @Option(name: .customLong("calendar"), help: "Calendar title. Repeat to select more than one Calendar.")
        var calendars: [String] = []

        @Option(help: "Calendar Source for the specified Calendar titles.")
        var source: String?

        @Flag(help: "Read every Calendar, overriding configured Calendar rules.")
        var allCalendars = false

        @Option(help: "Maximum Events per page (default: 25).")
        var limit: Int?

        @Option(help: "Resume from nextCursor.")
        var cursor: String?

        @Flag(help: "Return all remaining Events in one page.")
        var all = false

        @OptionGroup var viewOptions: CobbleViewOptions

        var readOptions: CalendarReadOptions {
            CalendarReadOptions(
                calendars: calendars, source: source, allCalendars: allCalendars,
                limit: limit, cursor: cursor, all: all, view: viewOptions.view ?? Self.defaultView
            )
        }
    }

    struct Calendars: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List readable Calendars and Calendar Sources.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .calendar(self, execute) }

        func execute(_ service: CalendarService) throws -> CalendarPage<CalendarInfo> {
            try service.calendars()
        }
    }

    struct Events: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List Events in an explicit date range.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .calendar(self, execute) }
        @OptionGroup var filters: Filters
        @Option(help: "Start date or ISO-8601 timestamp.")
        var from: String
        @Option(name: .customLong("to"), help: "Inclusive local end date or ISO-8601 timestamp.")
        var end: String

        func execute(_ service: CalendarService) throws -> CalendarPage<CalendarEventSummary> {
            try service.events(from: from, to: end, options: filters.readOptions)
        }
    }

    struct Search: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Find Events by title, location, notes, or organizer and attendee names and emails."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .calendar(self, execute) }
        @OptionGroup var filters: Filters
        @Argument(help: "Text to find.")
        var query: String
        @Option(help: "Start date or ISO-8601 timestamp (default: six months ago).")
        var from: String?
        @Option(name: .customLong("to"), help: "End date or ISO-8601 timestamp (default: six months ahead).")
        var end: String?

        func execute(_ service: CalendarService) throws -> CalendarPage<CalendarEventSummary> {
            try service.search(query: query, from: from, to: end, options: filters.readOptions)
        }
    }

    struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Read full Event details.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .calendar(self, execute) }
        static let defaultView: OutputView = .full
        @OptionGroup var viewOptions: CobbleViewOptions
        @Argument(help: "Event or Occurrence ID from Calendar results.")
        var id: String

        func execute(_ service: CalendarService) throws -> CalendarPage<CalendarEventDetail> {
            try service.get(id: id, view: viewOptions.view ?? Self.defaultView)
        }
    }
}

extension CommandRoute {
    /// A Calendar command; `writes` puts it on Calendar's Write Lane.
    static func calendar<Item: Encodable & Sendable>(
        _ command: some CobbleCommand, writes: Bool = false,
        _ execute: @escaping (CalendarService) throws -> CalendarPage<Item>
    ) -> CommandRoute {
        let body: Body = { _, _, host in
            let result = try execute(CalendarCLI.service(host))
            return try command.renderPage(result)
        }
        guard writes else { return .host(domain: CobbleCalendarDomain.descriptor, body) }
        return .write(to: CobbleCalendarDomain.descriptor, dryRun: false, body)
    }
}

extension CalendarCLI {
    /// Calendar over the host's warm EventKit store and shared contact cache, or a fresh store in-process.
    static func service(_ host: WarmHostInvocation?) throws -> CalendarService {
        guard let host else { return try CalendarService(config: SmithConfigLoader.load().calendar) }
        return CalendarService(
            store: warmStore(host) ?? LiveEventKitCalendarStore(),
            contactResolver: host.contactResolver,
            config: host.context.config.calendar
        )
    }

    static func warmStore(_ host: WarmHostInvocation?) -> LiveEventKitCalendarStore? {
        host?.service(of: CobbleCalendarDomain.descriptor)
    }
}

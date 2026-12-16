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
            Calendars.self, List.self, Get.self, Create.self, Update.self, Delete.self
        ]
    )

    struct Filters: ParsableArguments {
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

    }

    struct Calendars: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List readable Calendars and Calendar Sources.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .calendar(self, execute) }

        func execute(_ service: CalendarService) throws -> CalendarPage<CalendarInfo> {
            try service.calendars()
        }
    }

    struct List: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "List Events: today by default, or six months either side of now with --query.",
            discussion: """
                --from and --to take YYYY-MM-DD, an ISO-8601 timestamp with a time zone, today, tomorrow, now, \
                or an offset such as +7d, -2h, or +30m. A day includes all of that local day.

                Without --query: no bounds reads today, --from alone reads that day, and --to alone reads from \
                today through --to. With --query: a missing bound is six months before or after now. \
                A window covers at most four years.
                """
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .calendar(self, execute) }
        @OptionGroup var filters: Filters
        @Option(parsing: .unconditional, help: "Start of the window.")
        var from: String?
        @Option(name: .customLong("to"), parsing: .unconditional, help: "Inclusive end of the window.")
        var end: String?
        @Option(help: "Text in the title, location, notes, or organizer and attendee names and emails.")
        var query: String?
        /// Semantic Index sync only: adds `notes` and `url` to each item.
        @Flag(help: .hidden) var indexFields = false

        func execute(_ service: CalendarService) throws -> CalendarPage<CalendarEventSummary> {
            try service.list(from: from, to: end, query: query, options: CalendarReadOptions(
                calendars: filters.calendars, source: filters.source, allCalendars: filters.allCalendars,
                limit: filters.limit, cursor: filters.cursor, all: filters.all, indexFields: indexFields
            ))
        }
    }

    struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Read full Event details.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .calendar(self, execute) }
        @Argument(help: "Event or Occurrence ID from Calendar results.")
        var id: String

        func execute(_ service: CalendarService) throws -> CalendarPage<CalendarEventDetail> {
            try service.get(id: id)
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
        return .write(to: CobbleCalendarDomain.descriptor, body)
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

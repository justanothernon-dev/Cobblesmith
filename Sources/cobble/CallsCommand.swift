import ArgumentParser
import CobblePhone
import Foundation
import SmithCore
import SmithIdentity

struct CallsCLI: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "calls",
        abstract: "Read macOS Call History passively through the Permission Host.",
        subcommands: [List.self, Get.self]
    )

    @OptionGroup var options: CobbleOptions

    var route: CommandRoute { .local { _, _ in try renderPage(SmithPage(results: [CallRecordItem]())) } }

    static func service(
        mode: DoctorExecutionMode, environment: any SystemEnvironment, host: WarmHostInvocation?
    ) -> CallsService {
        CallsService(
            environment: environment,
            executionMode: mode,
            contactResolver: host?.contactResolver ?? ContactResolver()
        )
    }

    struct List: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List recent Call History records."
        )
        static let defaultView: OutputView = .summary

        @Option(help: "incoming, outgoing, or missed.") var direction: String?
        @Option(help: "telephony, facetime, or other.") var service: String?
        @Option(help: "audio, video, or unknown.") var media: String?
        @Option(help: "Contact name or Handle.") var contact: String?
        @Option(help: "Lower time bound (20m, 12h, 3d, 2w, today, YYYY-MM-DD, ISO-8601).") var since: String?
        @Option(help: "Upper time bound; a date-only value includes that day.") var before: String?
        @Flag(help: "Only unread (unseen missed) calls.") var unread = false
        @Option(help: "Page size (1-200).") var limit: Int = CallsSchemaConstants.defaultLimit
        @Option(help: "nextCursor from the previous page.") var cursor: String?
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { mode, environment, host in
                let filter = try makeFilter(now: Date())
                return try renderPage(CallsCLI.service(mode: mode, environment: environment, host: host).list(filter))
            }
        }

        func makeFilter(now: Date) throws -> CallsListFilter {
            CallsListFilter(
                direction: try Self.parse(direction, flag: "--direction"),
                service: try Self.parse(service, flag: "--service"),
                media: try Self.parse(media, flag: "--media"),
                contact: contact?.trimmingCharacters(in: .whitespacesAndNewlines),
                since: try since.map { try SmithTimeParser.parse($0, now: now) },
                before: try before.map { try SmithTimeParser.parseUpperBound($0, now: now) },
                unreadOnly: unread,
                limit: limit,
                cursor: try cursor.map(PhoneCursor.decode),
                view: viewOptions.view ?? Self.defaultView
            )
        }

        private static func parse<Value: RawRepresentable & CaseIterable>(
            _ raw: String?, flag: String
        ) throws -> Value? where Value.RawValue == String {
            guard let raw else { return nil }
            guard let value = Value(rawValue: raw.lowercased()) else {
                let allowed = Value.allCases.map(\.rawValue).joined(separator: ", ")
                throw PhoneErrors.usageError("Invalid \(flag) value '\(raw)'.", hint: "Use one of: \(allowed).")
            }
            return value
        }
    }

    struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "get",
            abstract: "Fetch one Call History record by ID."
        )
        static let defaultView: OutputView = .full

        @Argument(help: "Call ID (ZUNIQUE_ID or local-only pk-<n>).") var id: String
        @OptionGroup var viewOptions: CobbleViewOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .host { mode, environment, host in
                let service = CallsCLI.service(mode: mode, environment: environment, host: host)
                return try renderPage(service.get(id: id, view: viewOptions.view ?? Self.defaultView))
            }
        }
    }
}

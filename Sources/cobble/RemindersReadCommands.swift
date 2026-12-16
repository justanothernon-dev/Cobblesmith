import ArgumentParser
import Foundation
import SmithCore
import CobbleReminders

extension RemindersCLI {
    struct ReadFlags: ParsableArguments {
        @Option(help: "Reminder List title or UUID.") var list: String?
        @Option(help: "Account name to disambiguate identically named lists.") var account: String?
        @Flag(help: "Read every Reminder List, overriding configured list rules.") var allLists = false
        @Option(help: "Filter to a Section title or UUID.") var section: String?
        @Option(help: "Filter to a hashtag name.") var tag: String?
        @Flag(help: "Filter to flagged Reminders only.") var flagged = false
        @Flag(help: "Include completed Reminders.") var completed = false
        @Flag(help: "Omit inline Reminder notes.") var noNotes = false
        @Flag(help: "Collapse inline open Subtasks to openSubtaskCount.") var noSubtasks = false
        @Option(help: "Maximum Reminders per page (default: 25).") var limit: Int?
        @Option(help: "Resume from nextCursor.") var cursor: String?
        @Flag(help: "Return all matching Reminders in one page.") var all = false
        @OptionGroup var viewOptions: CobbleViewOptions

        func readOptions(
            defaultView: OutputView = .summary,
            beforeTodayOnly: Bool = false,
            includeCreatedToday: Bool = false
        ) -> RemindersReadOptions {
            RemindersReadOptions(
                list: list, account: account, allLists: allLists, section: section, tag: tag,
                flaggedOnly: flagged, includeCompleted: completed, includeNotes: !noNotes,
                includeSubtasks: !noSubtasks, beforeTodayOnly: beforeTodayOnly,
                includeCreatedToday: includeCreatedToday,
                limit: limit, cursor: cursor, all: all, view: viewOptions.view ?? defaultView
            )
        }
    }

    struct Today: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "List Reminders due, starting, or with an active Early Reminder today."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @OptionGroup var flags: ReadFlags
        @Flag(help: "Also include open undated Reminders created today.") var createdToday = false
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
            try service.today(options: flags.readOptions(includeCreatedToday: createdToday))
        }
    }

    struct Tomorrow: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "List Reminders due, starting, or with an active Early Reminder tomorrow."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @OptionGroup var flags: ReadFlags
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
            try service.tomorrow(options: flags.readOptions())
        }
    }

    struct Week: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "List Reminders due, starting, or with an active Early Reminder in the next seven days."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @OptionGroup var flags: ReadFlags
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
            try service.week(options: flags.readOptions())
        }
    }

    struct Upcoming: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "List Reminders due, starting, or with an active Early Reminder in a number of days."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @OptionGroup var flags: ReadFlags
        @Argument(help: "Number of days starting today.") var days: Int = 7
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
            try service.upcoming(days: days, options: flags.readOptions())
        }
    }

    struct Overdue: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List overdue open Reminders.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @OptionGroup var flags: ReadFlags
        @Flag(help: "Restrict to Reminders due strictly before today.") var beforeToday = false
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
            try service.overdue(options: flags.readOptions(beforeTodayOnly: beforeToday))
        }
    }

    struct Now: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "List overdue Reminders plus timed Reminders due before the top of the next hour."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @OptionGroup var flags: ReadFlags
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
            try service.nowWindow(options: flags.readOptions())
        }
    }

    struct Due: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "List Reminders due, starting, or with an active Early Reminder in an explicit window."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @OptionGroup var flags: ReadFlags
        @Option(help: "Start date or timestamp.") var from: String
        @Option(name: .customLong("to"), help: "End date or timestamp.") var end: String
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
            try service.due(from: from, to: end, options: flags.readOptions())
        }
    }

    struct ListCmd: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List Reminders.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @OptionGroup var flags: ReadFlags
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
            try service.list(options: flags.readOptions())
        }
    }

    struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Read full Reminder details.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @Argument(help: "Reminder UUID, URI, or unambiguous >=8-char hex prefix.") var id: String
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
            try service.get(id: id, view: viewOptions.view ?? .full)
        }
    }

    struct Search: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Search Reminders across title, notes, tags, URLs.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @OptionGroup var flags: ReadFlags
        @Argument(help: "Text to find.") var query: String
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
            try service.search(query: query, options: flags.readOptions())
        }
    }

    struct Lists: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List Reminder Lists.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @Flag(help: "Include lists hidden by configured rules.") var allLists = false
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderListRecord> {
            try service.lists(includeAll: allLists)
        }
    }

    struct Groups: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List Reminder List Groups.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderGroupRecord> {
            try service.groups()
        }
    }

    struct Sections: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List Sections inside a Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @Argument(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        func execute(
            _ service: RemindersReadService
        ) throws -> SmithPage<RemindersOutcomeExtras, ReminderSectionSummary> {
            try service.sections(list: list, account: account)
        }
    }

    struct Tags: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List synced Reminder tags and counts.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderTagRecord> {
            try service.tags()
        }
    }

    struct SmartLists: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "smart-lists", abstract: "List Smart Lists.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        func execute(
            _ service: RemindersReadService
        ) throws -> SmithPage<RemindersOutcomeExtras, ReminderSmartListRecord> {
            try service.smartLists(view: viewOptions.view ?? .summary)
        }
    }

    struct Templates: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List Reminder Templates.")
        @OptionGroup var options: CobbleOptions
        @OptionGroup var viewOptions: CobbleViewOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        func execute(
            _ service: RemindersReadService
        ) throws -> SmithPage<RemindersOutcomeExtras, ReminderTemplateRecord> {
            try service.templates(view: viewOptions.view ?? .summary)
        }
    }

    struct Deleted: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List recoverable Recently Deleted Reminders.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        func execute(
            _ service: RemindersReadService
        ) throws -> SmithPage<RemindersOutcomeExtras, DeletedReminderRecord> {
            try service.deleted()
        }
    }

    struct Sharees: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List sharees on a shared Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @Argument(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        func execute(
            _ service: RemindersReadService
        ) throws -> SmithPage<RemindersOutcomeExtras, ReminderShareeRecord> {
            try service.sharees(list: list, account: account)
        }
    }

    struct Export: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Export matching Reminders as JSON or CSV.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .host(domain: CobbleRemindersDomain.descriptor, rendered) }
        @OptionGroup var flags: ReadFlags
        @Option(help: "Export format: json or csv.") var format: String = "json"

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) throws -> PermissionHostOneShotResult {
            let output = try RemindersCLI.readService(host).export(
                format: format, options: flags.readOptions(defaultView: .full)
            )
            if output.format.lowercased() == "csv", let csv = output.csvText {
                let warnings = (output.page.outcome.warnings ?? []).map { "warning: \($0)\n" }.joined()
                return .init(exitCode: 0, stdout: Data(csv.utf8), stderr: Data(warnings.utf8))
            }
            return try renderPage(output.page)
        }
    }
}

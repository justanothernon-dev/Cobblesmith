import ArgumentParser
import Foundation
import GrannyCore
import GrannyReminders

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
        @Flag(help: "Include full untruncated Reminder notes.") var fullNotes = false
        @Flag(help: "Collapse inline open Subtasks to openSubtaskCount.") var noSubtasks = false
        @Option(help: "Maximum Reminders per page (default: 25).") var limit: Int?
        @Option(help: "Resume from meta.nextCursor.") var cursor: String?
        @Flag(help: "Return all matching Reminders in one page.") var all = false

        func readOptions(beforeTodayOnly: Bool = false) -> RemindersReadOptions {
            RemindersReadOptions(
                list: list, account: account, allLists: allLists, section: section, tag: tag,
                flaggedOnly: flagged, includeCompleted: completed, includeNotes: !noNotes,
                fullNotes: fullNotes, includeSubtasks: !noSubtasks, beforeTodayOnly: beforeTodayOnly,
                limit: limit, cursor: cursor, all: all
            )
        }
    }

    struct Today: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "List Reminders due today.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var flags: ReadFlags
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderRecord> {
            try service.today(options: flags.readOptions())
        }
    }

    struct Tomorrow: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "List Reminders due tomorrow.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var flags: ReadFlags
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderRecord> {
            try service.tomorrow(options: flags.readOptions())
        }
    }

    struct Week: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "List Reminders due in the next seven days.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var flags: ReadFlags
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderRecord> {
            try service.week(options: flags.readOptions())
        }
    }

    struct Upcoming: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "List Reminders due in a number of days.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var flags: ReadFlags
        @Argument(help: "Number of days starting today.") var days: Int = 7
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderRecord> {
            try service.upcoming(days: days, options: flags.readOptions())
        }
    }

    struct Overdue: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "List overdue open Reminders.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var flags: ReadFlags
        @Flag(help: "Restrict to Reminders due strictly before today.") var beforeToday = false
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderRecord> {
            try service.overdue(options: flags.readOptions(beforeTodayOnly: beforeToday))
        }
    }

    struct Now: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(
            abstract: "List overdue Reminders plus timed Reminders due before the top of the next hour."
        )
        @OptionGroup var options: GrannyOptions
        @OptionGroup var flags: ReadFlags
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderRecord> {
            try service.nowWindow(options: flags.readOptions())
        }
    }

    struct Due: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "List Reminders due in an explicit window.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var flags: ReadFlags
        @Option(help: "Start date or timestamp.") var from: String
        @Option(name: .customLong("to"), help: "End date or timestamp.") var end: String
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderRecord> {
            try service.due(from: from, to: end, options: flags.readOptions())
        }
    }

    struct ListCmd: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(commandName: "list", abstract: "List Reminders.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var flags: ReadFlags
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderRecord> {
            try service.list(options: flags.readOptions())
        }
    }

    struct Get: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "Read full Reminder details.")
        @OptionGroup var options: GrannyOptions
        @Argument(help: "Reminder UUID, URI, or unambiguous >=8-char hex prefix.") var id: String
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderRecord> {
            try service.get(id: id)
        }
    }

    struct Search: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "Search Reminders across title, notes, tags, URLs.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var flags: ReadFlags
        @Argument(help: "Text to find.") var query: String
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderRecord> {
            try service.search(query: query, options: flags.readOptions())
        }
    }

    struct Lists: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "List Reminder Lists.")
        @OptionGroup var options: GrannyOptions
        @Flag(help: "Include lists hidden by configured rules.") var allLists = false
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderListRecord> {
            try service.lists(includeAll: allLists)
        }
    }

    struct Groups: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "List Reminder List Groups.")
        @OptionGroup var options: GrannyOptions
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderGroupRecord> {
            try service.groups()
        }
    }

    struct Sections: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "List Sections inside a Reminder List.")
        @OptionGroup var options: GrannyOptions
        @Argument(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderSectionSummary> {
            try service.sections(list: list, account: account)
        }
    }

    struct Tags: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "List synced Reminder tags and counts.")
        @OptionGroup var options: GrannyOptions
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderTagRecord> {
            try service.tags()
        }
    }

    struct SmartLists: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(commandName: "smart-lists", abstract: "List Smart Lists.")
        @OptionGroup var options: GrannyOptions
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderSmartListRecord> {
            try service.smartLists()
        }
    }

    struct Templates: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "List Reminder Templates.")
        @OptionGroup var options: GrannyOptions
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderTemplateRecord> {
            try service.templates()
        }
    }

    struct Deleted: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "List recoverable Recently Deleted Reminders.")
        @OptionGroup var options: GrannyOptions
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<DeletedReminderRecord> {
            try service.deleted()
        }
    }

    struct Sharees: RemindersReadCommandProtocol {
        static let configuration = CommandConfiguration(abstract: "List sharees on a shared Reminder List.")
        @OptionGroup var options: GrannyOptions
        @Argument(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<ReminderShareeRecord> {
            try service.sharees(list: list, account: account)
        }
    }

    struct Export: WarmHostCommand {
        static let configuration = CommandConfiguration(abstract: "Export matching Reminders as JSON or CSV.")
        @OptionGroup var options: GrannyOptions
        @OptionGroup var flags: ReadFlags
        @Option(help: "Export format: json or csv.") var format: String = "json"

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) throws -> PermissionHostOneShotResult {
            let config = try host?.context.config ?? GrannyConfigLoader.load()
            let output = try RemindersReadService(
                actor: host?.services.remindersActor ?? RemindersSerialActor(),
                config: config.reminders
            ).export(format: format, options: flags.readOptions())
            if output.format.lowercased() == "csv", let csv = output.csvText {
                let warnings = output.meta.warnings.map { "warning: \($0)\n" }.joined()
                return .init(exitCode: 0, stdout: Data(csv.utf8), stderr: Data(warnings.utf8))
            }
            return try render(
                meta: output.meta,
                results: output.records,
                exitCode: .success,
                preservingFalseFor: RemindersCLI.readFalseKeys,
                preservingEmptyArraysFor: ["subtasks"]
            )
        }
    }
}

extension RemindersCLI {
    static var readFalseKeys: Set<String> {
        ["partial", "completed", "flagged", "urgent", "notesTruncated", "verified", "allDay", "pinned", "shared",
         "currentUser"]
    }
}

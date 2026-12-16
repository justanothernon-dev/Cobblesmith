import ArgumentParser
import Foundation
import SmithCore
import CobbleReminders

extension RemindersCLI {
    struct ListCmd: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List Reminders by filter, date window, or overdue state.",
            discussion: """
            Date windows (--window today|tomorrow|<N>d|<N>h and --from/--to) also return open Reminders whose \
            start date has arrived or whose Early Reminder has fired. --overdue and --window now match due dates only.
            """
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @Option(help: "Date window: today, tomorrow, now, <N>d, or <N>h.") var window: String?
        @Flag(help: "Open Reminders whose due date or time has passed.") var overdue = false
        @Flag(help: "With --window today, also open undated Reminders created today.") var createdToday = false
        @Option(help: "Window start date or ISO 8601 timestamp.") var from: String?
        @Option(name: .customLong("to"), help: "Window end date or ISO 8601 timestamp.") var end: String?
        @Option(help: "Completion state: open, completed, or all.") var state: RemindersStateFilter = .open
        @Option(help: "Text to find in title, notes, tags, or links.") var query: String?
        @Option(help: "Reminder List title or UUID.") var list: String?
        @Option(help: "Account name to disambiguate identically named lists.") var account: String?
        @Flag(help: "Include lists outside the configured reminders.lists allowlist.") var allLists = false
        @Option(help: "Section title or UUID.") var section: String?
        @Option(help: "Tag name.") var tag: String?
        @Flag(help: "Flagged Reminders only.") var flagged = false
        @Option(help: "Parent Reminder ID: list its Subtasks.") var parent: String?
        @Option(help: "Reminders per page (1-500, default 25).") var limit: Int?
        @Option(help: "Resume from nextCursor.") var cursor: String?

        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
            try service.list(options: RemindersReadOptions(
                list: list, account: account, allLists: allLists, section: section, tag: tag, flaggedOnly: flagged,
                state: state, query: query, parent: parent, window: try window.map(RemindersWindow.init(parsing:)),
                overdue: overdue, from: from, end: end, createdToday: createdToday, limit: limit, cursor: cursor
            ))
        }
    }

    struct Get: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "Read one Reminder in full: notes, every Subtask, attachments, and alarms."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @Argument(help: "Reminder UUID, URI, or unambiguous >=8-char hex prefix.") var id: String
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
            try service.get(id: id)
        }
    }

    struct Tags: CobbleCommand {
        static let configuration = CommandConfiguration(
            abstract: "List synced Reminder tags with open and total counts."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        func execute(_ service: RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, ReminderTagRecord> {
            try service.tags()
        }
    }

    struct Deleted: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List recoverable Recently Deleted Reminders.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @Option(help: "Reminders per page (1-500, default 25).") var limit: Int?
        @Option(help: "Resume from nextCursor.") var cursor: String?
        func execute(
            _ service: RemindersReadService
        ) throws -> SmithPage<RemindersOutcomeExtras, DeletedReminderRecord> {
            try service.deleted(limit: limit, cursor: cursor)
        }
    }

    struct Sharees: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "List sharees on a shared Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @Option(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        func execute(
            _ service: RemindersReadService
        ) throws -> SmithPage<RemindersOutcomeExtras, ReminderShareeRecord> {
            try service.sharees(list: list, account: account)
        }
    }
}

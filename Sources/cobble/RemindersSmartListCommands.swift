import ArgumentParser
import Foundation
import SmithCore
import CobbleReminders

extension RemindersCLI {
    struct SmartListRuleFlags: ParsableArguments {
        @Option(help: "Rule combinator: all or any.") var match: String?
        @Option(name: .customLong("tag"), help: "Required tag (repeat).") var tags: [String] = []
        @Option(help: "Date preset: today.") var date: String?
        @Option(help: "Range start date YYYY-MM-DD.") var from: String?
        @Option(name: .customLong("to"), help: "Range end date YYYY-MM-DD.") var end: String?
        @Option(help: "Time bucket: morning, afternoon, evening, night, no-time.") var time: String?
        @Option(help: "Priority: none, low, medium, high.") var priority: String?
        @Option(help: "true matches flagged Reminders; false matches unflagged ones.") var flagged: Bool?
        @Option(help: "Vehicle trigger: connected or disconnected.") var vehicle: String?
        @OptionGroup var place: LocationFlags
        @Option(help: "Reminder List to include (repeat).") var includeList: [String] = []
        @Option(help: "Reminder List to exclude (repeat).") var excludeList: [String] = []

        var hasAnyRule: Bool {
            match != nil || !tags.isEmpty || date != nil || from != nil || end != nil || time != nil
                || priority != nil || flagged != nil || vehicle != nil || place.input != nil
                || !includeList.isEmpty || !excludeList.isEmpty
        }

        var filterInput: ReminderSmartListFilterInput {
            ReminderSmartListFilterInput(
                match: match ?? "all", tags: tags, datePreset: date, dateFrom: from, dateTo: end, timeOfDay: time,
                priority: priority, flagged: flagged, location: place.input, vehicle: vehicle,
                includeLists: includeList, excludeLists: excludeList
            )
        }
    }

    struct SmartListCLI: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "smart-list", abstract: "Create, update, or delete a custom Smart List.",
            subcommands: [SLCreate.self, SLUpdate.self, SLDelete.self]
        )
    }

    struct SLCreate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "create", abstract: "Create a custom Smart List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Option(help: "Smart List title.") var title: String
        @Option(help: "Account name.") var account: String?
        @OptionGroup var rules: SmartListRuleFlags
        @OptionGroup var appearance: AppearanceFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.createSmartList(
                title: title, account: account, filter: rules.filterInput, appearance: appearance.input
            )
        }
    }

    struct SLUpdate: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "update", abstract: "Rename, restyle, re-rule, or pin a custom Smart List.",
            discussion: "Rule flags replace every existing rule, so they require --replace-rules."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Smart List title or UUID.") var target: String
        @Option(help: "New title.") var title: String?
        @Flag(help: "Confirm the rule flags replace every existing rule.") var replaceRules = false
        @Option(help: "true pins; false unpins.") var pinned: Bool?
        @OptionGroup var rules: SmartListRuleFlags
        @OptionGroup var appearance: AppearanceFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            let edits = title != nil || replaceRules || rules.hasAnyRule || appearance.input != nil
            if let pin = try RemindersCLI.pinOnly(pinned, otherEdits: edits) {
                return try await service.setSmartListPinned(target: target, pinned: pin)
            }
            return try await service.updateSmartList(
                target: target, newTitle: title, filter: rules.hasAnyRule ? rules.filterInput : nil,
                replaceRules: replaceRules, appearance: appearance.input
            )
        }
    }

    struct SLDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "delete", abstract: "Delete a custom Smart List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Smart List title or UUID.") var target: String
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.deleteSmartList(target: target)
        }
    }

    struct TemplateCLI: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "template", abstract: "Save, apply, or delete a Reminder Template.",
            subcommands: [TplCreate.self, TplApply.self, TplDelete.self]
        )
    }

    struct TplCreate: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "create", abstract: "Save a Reminder List as a Template."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Option(help: "Template title.") var title: String
        @Option(help: "Source Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.createTemplate(title: title, fromList: list, account: account)
        }
    }

    struct TplApply: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "apply", abstract: "Create a new Reminder List from a Template."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Template title or UUID.") var target: String
        @Option(help: "Title of the new Reminder List.") var title: String
        @Option(help: "Account name.") var account: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.applyTemplate(target: target, newListTitle: title, account: account)
        }
    }

    struct TplDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "delete", abstract: "Delete a Template.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Template title or UUID.") var target: String
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.deleteTemplate(target: target)
        }
    }
}

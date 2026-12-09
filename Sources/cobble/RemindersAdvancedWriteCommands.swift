import ArgumentParser
import Foundation
import SmithCore
import SmithIdentity
import CobbleReminders

extension RemindersCLI {
    struct GroupCreate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "group-create", abstract: "Create a List Group.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "List Group title.") var title: String
        @Option(help: "Account name.") var account: String?
        @Option(name: .customLong("list"), help: "Initial child Reminder List.") var lists: [String] = []
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.createGroup(title: title, account: account, lists: lists)
        }
    }

    struct GroupUpdate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "group-update", abstract: "Update a List Group.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target List Group title or UUID.") var target: String
        @Option(help: "New title.") var title: String?
        @Option(name: .customLong("lists"), parsing: .upToNextOption, help: "Ordered child Reminder Lists.")
        var lists: [String] = []
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.updateGroup(
                target: target, newTitle: title, orderedLists: lists.isEmpty ? nil : lists
            )
        }
    }

    struct GroupReorder: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "group-reorder", abstract: "Reorder a List Group.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target List Group title or UUID.") var target: String
        @Option(help: "Account name.") var account: String?
        @OptionGroup var placement: PlacementFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.reorderGroup(
                target: target, account: account, placement: placement.spec
            )
        }
    }

    struct GroupDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "group-delete", abstract: "Delete a List Group.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target List Group title or UUID.") var target: String
        @Flag(help: "Delete contained Reminder Lists instead of preserving them.") var deleteLists = false
        @Flag(help: "Required when --delete-lists is set.") var force = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.deleteGroup(target: target, deleteLists: deleteLists, force: force)
        }
    }

    struct SmartListFilterFlags: ParsableArguments {
        @Option(help: "Rule combinator: all or any.") var match: String = "all"
        @Option(name: .customLong("tag"), help: "Required tag.") var tags: [String] = []
        @Flag(help: "Match untagged items.") var untagged = false
        @Option(help: "Date preset: today.") var date: String?
        @Option(help: "Range start date YYYY-MM-DD.") var from: String?
        @Option(name: .customLong("to"), help: "Range end date YYYY-MM-DD.") var end: String?
        @Option(help: "Relative range expression.") var relative: String?
        @Option(help: "Time bucket: morning, afternoon, evening, night.") var time: String?
        @Option(help: "Priority: none, low, medium, high.") var priority: String?
        @Flag(inversion: .prefixedNo, help: "Flagged filter.") var flagged: Bool?
        @Option(help: "Vehicle trigger: connected or disconnected.") var vehicle: String?
        @OptionGroup var place: LocationFlags

        var location: ReminderLocationInput? { place.input }

        @Option(help: "Single included Reminder List.") var includeList: [String] = []
        @Option(help: "Excluded Reminder List.") var excludeList: [String] = []

        var hasAnyFilter: Bool {
            !tags.isEmpty || untagged || date != nil || from != nil || end != nil || relative != nil
                || time != nil || priority != nil || flagged != nil || !includeList.isEmpty || !excludeList.isEmpty
                || vehicle != nil || location != nil || match != "all"
        }

        var filterInput: ReminderSmartListFilterInput {
            ReminderSmartListFilterInput(
                match: match, tags: tags, untagged: untagged, datePreset: date, dateFrom: from, dateTo: end,
                relativeRange: relative, timeOfDay: time, priority: priority, flagged: flagged,
                location: location, vehicle: vehicle, includeLists: includeList, excludeLists: excludeList
            )
        }
    }

    struct SmartListCLI: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "smart-list",
            abstract: "Manage custom Smart Lists.",
            subcommands: [SLCreate.self, SLUpdate.self, SLDelete.self, SLPin.self, SLUnpin.self]
        )
    }

    struct SLCreate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "create", abstract: "Create a custom Smart List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Smart List title.") var title: String
        @Option(help: "Account name.") var account: String?
        @OptionGroup var filter: SmartListFilterFlags
        @OptionGroup var appearance: AppearanceFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.createSmartList(
                title: title, account: account, filter: filter.filterInput, appearance: appearance.input
            )
        }
    }

    struct SLUpdate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "update", abstract: "Update a custom Smart List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Smart List title or UUID.") var target: String
        @Option(help: "New title.") var title: String?
        @OptionGroup var filter: SmartListFilterFlags
        @OptionGroup var appearance: AppearanceFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.updateSmartList(
                target: target, newTitle: title, filter: filter.hasAnyFilter ? filter.filterInput : nil,
                appearance: appearance.input
            )
        }
    }

    struct SLDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "delete", abstract: "Delete a custom Smart List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Smart List title or UUID.") var target: String
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.deleteSmartList(target: target)
        }
    }

    struct SLPin: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "pin", abstract: "Pin a Smart List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Smart List title or UUID.") var target: String
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.setSmartListPinned(target: target, pinned: true)
        }
    }

    struct SLUnpin: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "unpin", abstract: "Unpin a Smart List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Smart List title or UUID.") var target: String
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.setSmartListPinned(target: target, pinned: false)
        }
    }

    struct TemplateCLI: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "template",
            abstract: "Manage Reminder Templates.",
            subcommands: [TplCreate.self, TplApply.self, TplDelete.self]
        )
    }

    struct TplCreate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "create", abstract: "Save a list as a Template.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Template title.") var title: String
        @Option(help: "Source Reminder List title or UUID.") var fromList: String
        @Option(help: "Account name.") var account: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.createTemplate(title: title, fromList: fromList, account: account)
        }
    }

    struct TplApply: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "apply", abstract: "Create a list from Template.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Template title or UUID.") var target: String
        @Option(help: "New Reminder List title.") var toList: String
        @Option(help: "Account name.") var account: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.applyTemplate(target: target, newListTitle: toList, account: account)
        }
    }

    struct TplDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "delete", abstract: "Delete a Template.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Template title or UUID.") var target: String
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.deleteTemplate(target: target)
        }
    }

    struct Restore: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Restore a Recently Deleted Reminder.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Deleted Reminder UUID.") var id: String
        @Option(help: "Destination Reminder List title or UUID.") var toList: String
        @Option(help: "Account name.") var account: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.restore(id: id, toList: toList, account: account)
        }
    }
}

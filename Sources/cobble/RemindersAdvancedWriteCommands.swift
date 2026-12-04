import ArgumentParser
import Foundation
import SmithCore
import SmithIdentity
import CobbleReminders

extension RemindersCLI {
    struct GroupCreate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "group-create", abstract: "Create a List Group.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "List Group title.") var title: String
        @Option(help: "Account name.") var account: String?
        @Option(name: .customLong("list"), help: "Initial child Reminder List.") var lists: [String] = []
        @Flag(help: "Preview without creating.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.createGroup(title: title, account: account, lists: lists, dryRun: dryRun)
        }
    }

    struct GroupUpdate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "group-update", abstract: "Update a List Group.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target List Group title or UUID.") var target: String
        @Option(help: "New title.") var title: String?
        @Option(name: .customLong("lists"), parsing: .upToNextOption, help: "Ordered child Reminder Lists.")
        var lists: [String] = []
        @Flag(help: "Preview without saving.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.updateGroup(
                target: target, newTitle: title, orderedLists: lists.isEmpty ? nil : lists, dryRun: dryRun
            )
        }
    }

    struct GroupReorder: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "group-reorder", abstract: "Reorder a List Group.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target List Group title or UUID.") var target: String
        @Option(help: "Account name.") var account: String?
        @OptionGroup var placement: PlacementFlags
        @Flag(help: "Preview without reordering.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.reorderGroup(
                target: target, account: account, placement: placement.spec, dryRun: dryRun
            )
        }
    }

    struct GroupDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "group-delete", abstract: "Delete a List Group.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target List Group title or UUID.") var target: String
        @Flag(help: "Delete contained Reminder Lists instead of preserving them.") var deleteLists = false
        @Flag(help: "Required when --delete-lists is set.") var force = false
        @Flag(help: "Preview without deleting.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.deleteGroup(target: target, deleteLists: deleteLists, force: force, dryRun: dryRun)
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
        @Option(help: "Specific location name.") var locationTitle: String?
        @Option(help: "Address of the specific location.") var locationAddress: String?
        @Option(help: "Specific location latitude.") var latitude: Double?
        @Option(help: "Specific location longitude.") var longitude: Double?
        @Option(help: "Specific location radius in meters.") var radius: Double?
        @Option(help: "Specific location trigger: arriving or leaving.") var proximity: String?

        var location: ReminderLocationInput? {
            guard locationTitle != nil || locationAddress != nil || latitude != nil || longitude != nil
                    || radius != nil || proximity != nil else { return nil }
            return .init(title: locationTitle, address: locationAddress, latitude: latitude, longitude: longitude,
                         radiusMeters: radius, proximity: proximity)
        }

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
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Smart List title.") var title: String
        @Option(help: "Account name.") var account: String?
        @OptionGroup var filter: SmartListFilterFlags
        @OptionGroup var appearance: AppearanceFlags
        @Flag(help: "Preview without creating.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.createSmartList(
                title: title, account: account, filter: filter.filterInput, appearance: appearance.input, dryRun: dryRun
            )
        }
    }

    struct SLUpdate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "update", abstract: "Update a custom Smart List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Smart List title or UUID.") var target: String
        @Option(help: "New title.") var title: String?
        @OptionGroup var filter: SmartListFilterFlags
        @OptionGroup var appearance: AppearanceFlags
        @Flag(help: "Preview without saving.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.updateSmartList(
                target: target, newTitle: title, filter: filter.hasAnyFilter ? filter.filterInput : nil,
                appearance: appearance.input, dryRun: dryRun
            )
        }
    }

    struct SLDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "delete", abstract: "Delete a custom Smart List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Smart List title or UUID.") var target: String
        @Flag(help: "Preview without deleting.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.deleteSmartList(target: target, dryRun: dryRun)
        }
    }

    struct SLPin: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "pin", abstract: "Pin a Smart List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Smart List title or UUID.") var target: String
        @Flag(help: "Preview without pinning.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.setSmartListPinned(target: target, pinned: true, dryRun: dryRun)
        }
    }

    struct SLUnpin: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "unpin", abstract: "Unpin a Smart List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Smart List title or UUID.") var target: String
        @Flag(help: "Preview without unpinning.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.setSmartListPinned(target: target, pinned: false, dryRun: dryRun)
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
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Template title.") var title: String
        @Option(help: "Source Reminder List title or UUID.") var fromList: String
        @Option(help: "Account name.") var account: String?
        @Flag(help: "Preview without saving.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.createTemplate(title: title, fromList: fromList, account: account, dryRun: dryRun)
        }
    }

    struct TplApply: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "apply", abstract: "Create a list from Template.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Template title or UUID.") var target: String
        @Option(help: "New Reminder List title.") var toList: String
        @Option(help: "Account name.") var account: String?
        @Flag(help: "Preview without creating.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.applyTemplate(target: target, newListTitle: toList, account: account, dryRun: dryRun)
        }
    }

    struct TplDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "delete", abstract: "Delete a Template.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Template title or UUID.") var target: String
        @Flag(help: "Preview without deleting.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.deleteTemplate(target: target, dryRun: dryRun)
        }
    }

    struct Restore: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Restore a Recently Deleted Reminder.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Deleted Reminder UUID.") var id: String
        @Option(help: "Destination Reminder List title or UUID.") var toList: String
        @Option(help: "Account name.") var account: String?
        @Flag(help: "Preview without restoring.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.restore(id: id, toList: toList, account: account, dryRun: dryRun)
        }
    }

    struct ReapSmoke: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "reap-smoke",
            abstract: "Remove orphaned cobble-ci-smoke-* disposable test containers.",
            shouldDisplay: false
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .write(to: CobbleRemindersDomain.descriptor, dryRun: false, rendered) }
        @Option(help: "Disposable smoke prefix (must begin with cobble-ci-smoke-).")
        var prefix: String = RemindersSmokeReaper.requiredPrefix

        func rendered(
            executionMode: DoctorExecutionMode,
            environment: any SystemEnvironment,
            host: WarmHostInvocation?
        ) async throws -> PermissionHostOneShotResult {
            let report = try await RemindersCLI.writeService(host).reapSmokeOrphans(prefix: prefix)
            return try render(
                meta: RemindersMeta(command: "reminders reap-smoke"),
                results: [report],
                exitCode: .success
            )
        }
    }
}

import ArgumentParser
import Foundation
import SmithCore
import CobbleReminders

extension RemindersCLI {
    struct Move: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Move a Reminder to another Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Reminder UUID, URI, or hex prefix.") var id: String?
        @Option(help: "Exact open Reminder title when omitting ID.") var title: String?
        @Option(help: "Source Reminder List.") var fromList: String?
        @Option(help: "Destination Reminder List.") var toList: String
        @Option(help: "Destination account.") var account: String?
        @Option(name: [.long, .customLong("to-section")], help: "Destination Section.") var section: String?
        @Flag(help: "Allow clone-and-delete across shared lists or active assignees.") var allowCopy = false
        @Flag(help: "Preview without moving.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.move(ReminderMoveRequest(
                targetId: id, matchTitle: title, fromList: fromList, toList: toList,
                toAccount: account, toSection: section, allowCopy: allowCopy, dryRun: dryRun
            ))
        }
    }

    struct Reorder: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Reorder a Reminder manually inside its list.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Reminder UUID, URI, or hex prefix.") var id: String?
        @Option(help: "Exact open Reminder title when omitting ID.") var title: String?
        @Option(help: "Scope --title lookup to this Reminder List.") var list: String?
        @OptionGroup var placement: PlacementFlags
        @Flag(help: "Preview without reordering.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.reorder(ReminderReorderRequest(
                targetId: id, matchTitle: title, list: list, placement: placement.spec, dryRun: dryRun
            ))
        }
    }

    struct ListCreate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "list-create", abstract: "Create a Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Reminder List title.") var title: String
        @Option(help: "Account name.") var account: String?
        @Option(help: "Parent List Group title or UUID.") var group: String?
        @OptionGroup var appearance: AppearanceFlags
        @Flag(help: "Preview without creating.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.createList(
                title: title, account: account, group: group, appearance: appearance.input, dryRun: dryRun
            )
        }
    }

    struct ListUpdate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "list-update", abstract: "Update a Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Reminder List title or UUID.") var target: String
        @Option(help: "Account name.") var account: String?
        @Option(help: "New title.") var title: String?
        @Option(help: "Parent List Group title or UUID.") var group: String?
        @Flag(help: "Remove from parent List Group.") var noGroup = false
        @OptionGroup var appearance: AppearanceFlags
        @Flag(help: "Preview without saving.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.updateList(
                target: target, account: account, newTitle: title, group: group,
                clearGroup: noGroup, appearance: appearance.input, dryRun: dryRun
            )
        }
    }

    struct ListDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "list-delete", abstract: "Delete a Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Reminder List title or UUID.") var target: String
        @Option(help: "Account name.") var account: String?
        @Flag(help: "Required when deleting a non-empty Reminder List.") var force = false
        @Flag(help: "Preview without deleting.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.deleteList(target: target, account: account, force: force, dryRun: dryRun)
        }
    }

    struct ListPin: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "list-pin", abstract: "Pin a Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Reminder List title or UUID.") var target: String
        @Option(help: "Account name.") var account: String?
        @Flag(help: "Preview without pinning.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.setListPinned(target: target, account: account, pinned: true, dryRun: dryRun)
        }
    }

    struct ListUnpin: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "list-unpin", abstract: "Unpin a Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Reminder List title or UUID.") var target: String
        @Option(help: "Account name.") var account: String?
        @Flag(help: "Preview without unpinning.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.setListPinned(target: target, account: account, pinned: false, dryRun: dryRun)
        }
    }

    struct SectionCreate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "section-create", abstract: "Create a Section.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Section title.") var title: String
        @Option(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        @Flag(help: "Preview without creating.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.createSection(title: title, list: list, account: account, dryRun: dryRun)
        }
    }

    struct SectionRename: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "section-rename", abstract: "Rename a Section.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Section title or UUID.") var target: String
        @Option(help: "Reminder List title or UUID.") var list: String
        @Option(help: "New Section title.") var title: String
        @Option(help: "Account name.") var account: String?
        @Flag(help: "Preview without renaming.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.renameSection(
                target: target, list: list, newTitle: title, account: account, dryRun: dryRun
            )
        }
    }

    struct SectionDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "section-delete", abstract: "Delete a Section.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Section title or UUID.") var target: String
        @Option(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        @Flag(help: "Preview without deleting.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.deleteSection(target: target, list: list, account: account, dryRun: dryRun)
        }
    }

    struct SectionReorder: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "section-reorder", abstract: "Reorder a Section.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, dryRun: dryRun, execute) }
        @Argument(help: "Target Section title or UUID.") var target: String
        @Option(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        @OptionGroup var placement: PlacementFlags
        @Flag(help: "Preview without reordering.") var dryRun = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput {
            try await service.reorderSection(
                target: target, list: list, placement: placement.spec, account: account, dryRun: dryRun
            )
        }
    }
}

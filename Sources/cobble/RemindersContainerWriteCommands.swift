import ArgumentParser
import Foundation
import SmithCore
import CobbleReminders

extension RemindersCLI {
    struct Move: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Move a Reminder to another Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Reminder UUID, URI, or hex prefix.") var id: String?
        @Option(help: "Exact open Reminder title when omitting ID.") var title: String?
        @Option(help: "Source Reminder List.") var fromList: String?
        @Option(help: "Destination Reminder List.") var toList: String
        @Option(help: "Destination account.") var account: String?
        @Option(name: [.long, .customLong("to-section")], help: "Destination Section.") var section: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            var request = ReminderMoveRequest(toList: toList)
            (request.targetId, request.matchTitle, request.fromList) = (id, title, fromList)
            (request.toAccount, request.toSection) = (account, section)
            return try await service.move(request)
        }
    }

    struct Reorder: CobbleCommand {
        static let configuration = CommandConfiguration(abstract: "Reorder a Reminder manually inside its list.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Reminder UUID, URI, or hex prefix.") var id: String?
        @Option(help: "Exact open Reminder title when omitting ID.") var title: String?
        @Option(help: "Scope --title lookup to this Reminder List.") var list: String?
        @OptionGroup var placement: PlacementFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            var request = ReminderReorderRequest(placement: placement.spec)
            (request.targetId, request.matchTitle, request.list) = (id, title, list)
            return try await service.reorder(request)
        }
    }

    struct ListCreate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "list-create", abstract: "Create a Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Reminder List title.") var title: String
        @Option(help: "Account name.") var account: String?
        @Option(help: "Parent List Group title or UUID.") var group: String?
        @OptionGroup var appearance: AppearanceFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.createList(
                title: title, account: account, group: group, appearance: appearance.input
            )
        }
    }

    struct ListUpdate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "list-update", abstract: "Update a Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Reminder List title or UUID.") var target: String
        @Option(help: "Account name.") var account: String?
        @Option(help: "New title.") var title: String?
        @Option(help: "Parent List Group title or UUID.") var group: String?
        @Flag(help: "Remove from parent List Group.") var noGroup = false
        @OptionGroup var appearance: AppearanceFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.updateList(
                target: target, account: account, newTitle: title, group: group,
                clearGroup: noGroup, appearance: appearance.input
            )
        }
    }

    struct ListDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "list-delete", abstract: "Delete a Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Reminder List title or UUID.") var target: String
        @Option(help: "Account name.") var account: String?
        @Flag(help: "Required when deleting a non-empty Reminder List.") var force = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.deleteList(target: target, account: account, force: force)
        }
    }

    struct ListPin: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "list-pin", abstract: "Pin a Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Reminder List title or UUID.") var target: String
        @Option(help: "Account name.") var account: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.setListPinned(target: target, account: account, pinned: true)
        }
    }

    struct ListUnpin: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "list-unpin", abstract: "Unpin a Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Reminder List title or UUID.") var target: String
        @Option(help: "Account name.") var account: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.setListPinned(target: target, account: account, pinned: false)
        }
    }

    struct SectionCreate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "section-create", abstract: "Create a Section.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Section title.") var title: String
        @Option(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.createSection(title: title, list: list, account: account)
        }
    }

    struct SectionRename: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "section-rename", abstract: "Rename a Section.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Section title or UUID.") var target: String
        @Option(help: "Reminder List title or UUID.") var list: String
        @Option(help: "New Section title.") var title: String
        @Option(help: "Account name.") var account: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.renameSection(
                target: target, list: list, newTitle: title, account: account
            )
        }
    }

    struct SectionDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "section-delete", abstract: "Delete a Section.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Section title or UUID.") var target: String
        @Option(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.deleteSection(target: target, list: list, account: account)
        }
    }

    struct SectionReorder: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "section-reorder", abstract: "Reorder a Section.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Target Section title or UUID.") var target: String
        @Option(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        @OptionGroup var placement: PlacementFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.reorderSection(
                target: target, list: list, placement: placement.spec, account: account
            )
        }
    }
}

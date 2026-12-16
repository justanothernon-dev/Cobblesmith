import ArgumentParser
import Foundation
import SmithCore
import CobbleReminders

extension RemindersCLI {
    struct SidebarCLI: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "sidebar",
            abstract: "Read and manage Reminder Lists, Sections, List Groups, Smart Lists, and Templates.",
            subcommands: [
                SidebarRead.self, SidebarListCLI.self, SectionCLI.self, GroupCLI.self, SmartListCLI.self,
                TemplateCLI.self
            ],
            defaultSubcommand: SidebarRead.self
        )
    }

    struct SidebarRead: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "show",
            abstract: "Read the sidebar (default): Reminder Lists with Sections, List Groups, Smart Lists, Templates."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersRead(self, execute) }
        @Option(help: "Only these kinds: lists, groups, smart-lists, templates.") var kind: [ReminderSidebarKind] = []
        @Flag(help: "Include lists outside the configured reminders.lists allowlist.") var allLists = false
        func execute(
            _ service: RemindersReadService
        ) throws -> SmithPage<RemindersOutcomeExtras, ReminderSidebarRow> {
            try service.sidebar(kinds: kind.isEmpty ? ReminderSidebarKind.allCases : kind, allLists: allLists)
        }
    }

    /// Rejects `--pinned` alongside other edits: pinning commits as its own save.
    static func pinOnly(_ pinned: Bool?, otherEdits: Bool) throws -> Bool? {
        guard let pinned else { return nil }
        guard !otherEdits else {
            throw SmithError(
                code: "conflicting_flags", message: "--pinned runs on its own; send other changes separately.",
                exitCode: .usageError
            )
        }
        return pinned
    }

    struct SidebarListCLI: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "list", abstract: "Create, update, or delete a Reminder List.",
            subcommands: [ListCreate.self, ListUpdate.self, ListDelete.self]
        )
    }

    struct ListCreate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "create", abstract: "Create a Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Option(help: "Reminder List title.") var title: String
        @Option(help: "Account name.") var account: String?
        @Option(help: "Parent List Group title or UUID.") var group: String?
        @OptionGroup var appearance: AppearanceFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.createList(title: title, account: account, group: group, appearance: appearance.input)
        }
    }

    struct ListUpdate: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "update", abstract: "Rename, restyle, regroup, or pin a Reminder List."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Reminder List title or UUID.") var target: String
        @Option(help: "Account name.") var account: String?
        @Option(help: "New title.") var title: String?
        @Option(help: "Parent List Group title or UUID.") var group: String?
        @Flag(help: "Remove from its List Group.") var noGroup = false
        @Option(help: "true pins; false unpins.") var pinned: Bool?
        @OptionGroup var appearance: AppearanceFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            let edits = title != nil || group != nil || noGroup || appearance.input != nil
            if let pin = try RemindersCLI.pinOnly(pinned, otherEdits: edits) {
                return try await service.setListPinned(target: target, account: account, pinned: pin)
            }
            return try await service.updateList(
                target: target, account: account, newTitle: title, group: group, clearGroup: noGroup,
                appearance: appearance.input
            )
        }
    }

    struct ListDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "delete", abstract: "Delete a Reminder List.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Reminder List title or UUID.") var target: String
        @Option(help: "Account name.") var account: String?
        @Flag(help: "Required when the Reminder List still holds Reminders.") var force = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.deleteList(target: target, account: account, force: force)
        }
    }

    struct SectionCLI: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "section", abstract: "Create, update, or delete a Section inside a Reminder List.",
            subcommands: [SectionCreate.self, SectionUpdate.self, SectionDelete.self]
        )
    }

    struct SectionCreate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "create", abstract: "Create a Section.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Option(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        @Option(help: "Section title.") var title: String
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.createSection(title: title, list: list, account: account)
        }
    }

    struct SectionUpdate: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "update", abstract: "Rename a Section, or reorder it among its siblings."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Section title or UUID.") var target: String
        @Option(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        @Option(help: "New Section title.") var title: String?
        @OptionGroup var placement: PlacementFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            switch (title, placement.spec.isSpecified) {
            case let (title?, false):
                return try await service.renameSection(target: target, list: list, newTitle: title, account: account)
            case (nil, true):
                return try await service.reorderSection(
                    target: target, list: list, placement: placement.spec, account: account
                )
            default:
                throw SmithError(
                    code: "conflicting_flags", message: "Pass either --title or one placement flag.",
                    exitCode: .usageError
                )
            }
        }
    }

    struct SectionDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "delete", abstract: "Delete a Section.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "Section title or UUID.") var target: String
        @Option(help: "Reminder List title or UUID.") var list: String
        @Option(help: "Account name.") var account: String?
        @Flag(help: "Required when the Section still holds Reminders.") var force = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.deleteSection(target: target, list: list, account: account, force: force)
        }
    }

    struct GroupCLI: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "group", abstract: "Create, update, or delete a List Group.",
            subcommands: [GroupCreate.self, GroupUpdate.self, GroupDelete.self]
        )
    }

    struct GroupCreate: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "create", abstract: "Create a List Group.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Option(help: "List Group title.") var title: String
        @Option(help: "Account name.") var account: String?
        @Option(name: .customLong("list"), help: "Initial child Reminder List (repeat).") var lists: [String] = []
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.createGroup(title: title, account: account, lists: lists)
        }
    }

    struct GroupUpdate: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "update", abstract: "Rename a List Group, order its lists, or move it in the sidebar."
        )
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "List Group title or UUID.") var target: String
        @Option(help: "Account name.") var account: String?
        @Option(help: "New title.") var title: String?
        @Option(name: .customLong("list"), help: "Every child Reminder List, in the new order (repeat).")
        var lists: [String] = []
        @OptionGroup var placement: PlacementFlags
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            let edits = title != nil || !lists.isEmpty
            guard edits != placement.spec.isSpecified else {
                throw SmithError(
                    code: "conflicting_flags", message: "Pass --title and --list edits, or one placement flag.",
                    exitCode: .usageError
                )
            }
            if placement.spec.isSpecified {
                return try await service.reorderGroup(target: target, account: account, placement: placement.spec)
            }
            return try await service.updateGroup(
                target: target, newTitle: title, orderedLists: lists.isEmpty ? nil : lists
            )
        }
    }

    struct GroupDelete: CobbleCommand {
        static let configuration = CommandConfiguration(commandName: "delete", abstract: "Delete a List Group.")
        @OptionGroup var options: CobbleOptions
        var route: CommandRoute { .remindersWrite(self, execute) }
        @Argument(help: "List Group title or UUID.") var target: String
        @Flag(help: "Delete its Reminder Lists too instead of keeping them.") var deleteLists = false
        @Flag(help: "Required with --delete-lists.") var force = false
        func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWritePage {
            try await service.deleteGroup(target: target, deleteLists: deleteLists, force: force)
        }
    }
}

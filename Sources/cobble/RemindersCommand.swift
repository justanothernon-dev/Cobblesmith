import ArgumentParser
import Foundation
import SmithCore
import SmithIdentity
import CobbleReminders

struct RemindersCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "reminders",
        abstract: "Read and manage Apple Reminders as JSON.",
        subcommands: [
            Today.self, Tomorrow.self, Week.self, Upcoming.self, Overdue.self, Now.self, Due.self,
            ListCmd.self, Get.self, Search.self, Lists.self, Groups.self, Sections.self, Tags.self,
            SmartLists.self, Templates.self, Deleted.self, Sharees.self, Export.self,
            Create.self, Update.self, Complete.self, Uncomplete.self, Delete.self, Move.self, Reorder.self,
            ListCreate.self, ListUpdate.self, ListDelete.self, ListPin.self, ListUnpin.self,
            SectionCreate.self, SectionRename.self, SectionDelete.self, SectionReorder.self,
            GroupCreate.self, GroupUpdate.self, GroupReorder.self, GroupDelete.self,
            SmartListCLI.self, TemplateCLI.self, Restore.self, ReapSmoke.self
        ]
    )
}

extension CommandRoute {
    static func remindersRead<Item: Codable & Sendable & Equatable>(
        _ command: some CobbleCommand,
        _ execute: @escaping (RemindersReadService) throws -> RemindersReadOutput<Item>
    ) -> CommandRoute {
        .host { _, _, host in
            let result = try execute(RemindersCLI.readService(host))
            return try command.render(meta: result.meta, results: result.results, exitCode: result.exitCode)
        }
    }

    /// A Reminders write: a dry run stays concurrent, a real write queues on the Reminders Write Lane.
    static func remindersWrite(
        _ command: some CobbleCommand, dryRun: Bool,
        _ execute: @escaping (RemindersWriteService, WarmHostInvocation?) async throws -> RemindersWriteOutput
    ) -> CommandRoute {
        .write(to: CobbleRemindersDomain.descriptor, dryRun: dryRun) { _, _, host in
            let result = try await execute(RemindersCLI.writeService(host), host)
            return try command.render(meta: result.meta, results: result.results, exitCode: result.exitCode)
        }
    }
}

extension RemindersCLI {
    /// Reminders reads on the host's warm serial actor, or a fresh actor in-process.
    static func readService(_ host: WarmHostInvocation?) throws -> RemindersReadService {
        RemindersReadService(actor: actor(host), config: try config(host).reminders)
    }

    /// Reminders writes on the host's warm serial actor and shared contact cache, or fresh ones in-process.
    static func writeService(_ host: WarmHostInvocation?) throws -> RemindersWriteService {
        RemindersWriteService(
            actor: actor(host),
            contactResolver: host?.contactResolver ?? ContactResolver(preferTargetedEmailLookups: false),
            config: try config(host).reminders
        )
    }

    private static func actor(_ host: WarmHostInvocation?) -> RemindersSerialActor {
        host?.service(of: CobbleRemindersDomain.descriptor) ?? RemindersSerialActor()
    }

    private static func config(_ host: WarmHostInvocation?) throws -> SmithConfig {
        try host?.context.config ?? SmithConfigLoader.load()
    }
}

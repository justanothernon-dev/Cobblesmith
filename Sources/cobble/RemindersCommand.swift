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
            ListCmd.self, Get.self, Tags.self, Deleted.self, Sharees.self,
            Create.self, Update.self, Move.self, Reorder.self, Delete.self,
            SidebarCLI.self
        ]
    )
}

extension CommandRoute {
    static func remindersRead<Item: Encodable & Sendable>(
        _ command: some CobbleCommand,
        _ execute: @escaping (RemindersReadService) throws -> SmithPage<RemindersOutcomeExtras, Item>
    ) -> CommandRoute {
        .host(domain: CobbleRemindersDomain.descriptor) { _, _, host in
            try command.renderPage(execute(RemindersCLI.readService(host)))
        }
    }

    /// A Reminders write, queued on the Reminders Write Lane.
    static func remindersWrite(
        _ command: some CobbleCommand,
        _ execute: @escaping (RemindersWriteService, WarmHostInvocation?) async throws -> RemindersWritePage
    ) -> CommandRoute {
        .write(to: CobbleRemindersDomain.descriptor) { _, _, host in
            try command.renderPage(await execute(RemindersCLI.writeService(host), host))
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

extension RemindersStateFilter: ExpressibleByArgument {}
extension ReminderSidebarKind: ExpressibleByArgument {}
extension ReminderClearField: ExpressibleByArgument {}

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

protocol RemindersReadCommandProtocol: WarmHostCommand {
    associatedtype Item: Codable & Sendable & Equatable
    func execute(_ service: RemindersReadService) throws -> RemindersReadOutput<Item>
}

extension RemindersReadCommandProtocol {
    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) throws -> PermissionHostOneShotResult {
        let config = try host?.context.config ?? SmithConfigLoader.load()
        let service = RemindersReadService(
            actor: host?.services.remindersActor ?? RemindersSerialActor(),
            config: config.reminders
        )
        let result = try execute(service)
        return try render(
            meta: result.meta,
            results: result.results,
            exitCode: result.exitCode,
            preservingFalseFor: RemindersCLI.readFalseKeys,
            preservingEmptyArraysFor: ["subtasks"]
        )
    }
}

protocol RemindersWriteCommandProtocol: WarmHostCommand, ScopeLevelDeclaring {
    var dryRun: Bool { get }
    func execute(_ service: RemindersWriteService, host: WarmHostInvocation?) async throws -> RemindersWriteOutput
}

extension RemindersWriteCommandProtocol {
    var scopeLevel: String { "rw" }
    var executionLane: PermissionHostWireRequest.Lane {
        dryRun ? .concurrent : .writeLane(of: CobbleRemindersDomain.descriptor)
    }

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        let config = try host?.context.config ?? SmithConfigLoader.load()
        let service = RemindersWriteService(
            actor: host?.services.remindersActor ?? RemindersSerialActor(),
            contactResolver: host?.services.contactResolver ?? ContactResolver(preferTargetedEmailLookups: false),
            config: config.reminders
        )
        let result = try await execute(service, host: host)
        return try render(
            meta: result.meta,
            results: result.results,
            exitCode: result.exitCode,
            preservingFalseFor: RemindersWriteOutput.preservedFalseKeys,
            preservingEmptyArraysFor: ["committedFields"]
        )
    }
}

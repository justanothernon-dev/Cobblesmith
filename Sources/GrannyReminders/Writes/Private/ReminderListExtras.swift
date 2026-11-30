import Foundation
import GrannyCore

struct ReminderListExtras: Sendable {
    let groupId: String?
    let accountName: String?
    let clearGroup: Bool
    let appearance: ReminderListAppearanceInput?
}

extension RemindersPublicWriteCoordinator {
    func listExtras(group: String?, account: String?, appearance: ReminderListAppearanceInput?, clear: Bool)
        async throws -> ReminderListExtras? {
        try ReminderAppearanceCatalog.validate(appearance)
        try RemindersPhase0.conflict([(group != nil, clear)], "list group")
        guard group != nil || clear || appearance?.emblem != nil || appearance?.emoji != nil else { return nil }
        guard let privateStore else { throw RemindersPhase0.privateWriteUnavailable(["list appearance or group"]) }
        try await requireAccess()
        let destinationGroup = try await run { _ in
            try privateStore.preflightCapabilities([.coreStoreReads, .listsAndGroups])
            return try group.map { try self.group($0, account: account, in: privateStore) }
        }
        return ReminderListExtras(groupId: destinationGroup?.id, accountName: destinationGroup?.account,
                                  clearGroup: clear, appearance: appearance)
    }

    func commitList(
        _ action: String, changes: [ReminderFieldChange], extras: ReminderListExtras?,
        publicWrite: @escaping @Sendable (any RemindersPublicStore) throws -> ReminderListRecord
    )
        async throws -> RemindersWriteOutput {
        try await run { store in
            var list = try publicWrite(store)
            let committed = changes.map(\.field)
            var pending: [String] = []
            if let extras, let privateStore {
                if extras.groupId != nil || extras.clearGroup { pending.append("group") }
                if extras.appearance != nil { pending.append("appearance") }
                do {
                    list = try privateStore.updateListMetadata(list, groupId: extras.groupId,
                                                               clearGroup: extras.clearGroup,
                                                               appearance: extras.appearance)
                } catch {
                    return uncertain(
                        action: action, id: list.id, committed: committed,
                        failed: pending, error: error)
                }
            }
            return output(
                action, [ReminderChanges.listReceipt(action, list, dryRun: false, changes: changes)],
                dryRun: false)
        }
    }
}

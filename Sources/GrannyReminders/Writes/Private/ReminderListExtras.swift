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
        _ action: String, changes: [ReminderFieldChange], publicFields: [String], extras: ReminderListExtras?,
        publicWrite: @escaping @Sendable (any RemindersPublicStore) throws -> ReminderListRecord
    )
        async throws -> RemindersWriteOutput {
        try await run { store in
            var pending: [String] = []
            if let extras {
                if extras.groupId != nil || extras.clearGroup { pending.append("group") }
                if extras.appearance != nil { pending.append("appearance") }
            }
            var list: ReminderListRecord
            do {
                list = try publicWrite(store)
            } catch where Self.isPostDispatchUncertain(error) {
                let savedId = (error as? GrannyError)?.nextCommand?.split(separator: " ").last
                    .flatMap { RemindersIdentifier.normalizeUUID(String($0)) } ?? ""
                return uncertain(
                    action: action, id: savedId, committed: [], failed: publicFields + pending, error: error
                )
            }
            if let extras, let privateStore {
                do {
                    list = try privateStore.updateListMetadata(list, groupId: extras.groupId,
                                                               clearGroup: extras.clearGroup,
                                                               appearance: extras.appearance)
                } catch {
                    return uncertain(
                        action: action, id: list.id, committed: publicFields,
                        failed: pending, error: error)
                }
            }
            return output(
                action, [ReminderChanges.listReceipt(action, list, dryRun: false, changes: changes)],
                dryRun: false)
        }
    }
}

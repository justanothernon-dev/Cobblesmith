import Foundation
import SmithCore

/// In-place cross-list moves (one `ReminderKit` save keeping every UUID) and manual sibling ordering.
extension RemindersWriteService {
    /// Moves each target into `toList`; a full UUID found only in Recently Deleted is restored there instead.
    public func move(
        targets: [String], toList: String, account: String? = nil, section: String? = nil
    ) async throws -> RemindersWritePage {
        try await eachTarget(targets, action: "move") { raw in
            var request = ReminderMoveRequest(toList: toList)
            (request.targetId, request.toAccount, request.toSection) = (raw, account, section)
            do {
                return try await move(request)
            } catch let error as SmithError where error.code == "reminder_not_found" {
                guard let uuid = RemindersIdentifier.normalizeUUID(raw),
                      try await run({ store in try store.deletedReminders().contains { $0.id == uuid } })
                else { throw error }
                guard section == nil else {
                    throw RemindersChecks.usage(
                        "restore_section_unsupported", "Restore into the list first, then move it into a Section."
                    )
                }
                return try await restore(id: uuid, toList: toList, account: account)
            }
        }
    }

    public func move(_ request: ReminderMoveRequest) async throws -> RemindersWritePage {
        try requireAccess()
        return try await run { store in
            let item = try target(.init(id: request.targetId, title: request.matchTitle, list: request.fromList),
                                  in: store)
            guard let source = try store.list(id: item.listId) else { throw RemindersNotFound.list() }
            let destination = try scopedList(request.toList, account: request.toAccount, in: store)
            try Self.checkMove(from: source, to: destination)
            var spec = ReminderMutationSpec(reminderId: item.id, listId: item.listId)
            spec.reparentToListId = destination.id
            spec.sectionId = try request.toSection.map { try section($0, listId: destination.id, in: store).id }
            let saved: ReminderRecord
            do {
                saved = try store.applyReminderMutation(spec)
            } catch let error as NativeUncertainWrite {
                return uncertain(action: "move", id: error.id, failed: spec.fieldNames, error: error)
            }
            let changes = ReminderChanges.diff(before: item, after: saved)
            return output([Self.reminderReceipt("move", saved, changes: changes)])
        }
    }

    public func reorder(_ request: ReminderReorderRequest) async throws -> RemindersWritePage {
        try request.placement.validate()
        return try await container("reorder") { store in
            let item = try target(.init(id: request.targetId, title: request.matchTitle, list: request.list),
                                  in: store)
            let placement = try normalizedPlacement(
                request.placement, item: item.id, parent: item.parentId, listId: item.listId, in: store)
            let order = try store.reorderReminder(id: item.id, listId: item.listId, placement: placement)
            return ReminderWriteReceipt(action: "reorder", id: item.id, title: item.title, orderedIds: order)
        }
    }

    /// Rejects, before any save, moves that stay in one list, cross accounts, or cross shared lists the account
    /// cannot move between.
    static func checkMove(from source: ReminderListRecord, to destination: ReminderListRecord) throws {
        guard source.id != destination.id else {
            throw RemindersChecks.usage("same_list_move", "The Reminder is already in '\(destination.title)'.")
        }
        guard let account = source.accountId ?? source.account,
              account == (destination.accountId ?? destination.account) else {
            throw RemindersChecks.usage("cross_account_move_unsupported", "Choose a list in the same account.")
        }
        let shared = source.shared == true || destination.shared == true
        guard !shared || (source.supportsMoveAcrossSharedLists && destination.supportsMoveAcrossSharedLists) else {
            throw RemindersChecks.usage(
                "shared_list_move_unsupported", "This account cannot move Reminders across shared lists.")
        }
    }

    /// Resolves a `before`/`after` anchor to a native sibling UUID under the same parent in the same list.
    func normalizedPlacement(
        _ placement: ReminderPlacementSpec, item: String?, parent: String?, listId: String,
        in store: any RemindersStore
    ) throws -> ReminderPlacementSpec {
        try placement.validate()
        guard let raw = placement.beforeId ?? placement.afterId else { return placement }
        let query = try RemindersIdentifier.Query(raw)
        let siblings = try store.reminderCandidates(inListId: listId, includeCompleted: true)
        let anchor = try query.resolve(
            in: siblings, id: \.id, nativeId: { _ in nil },
            candidate: { SmithCandidate(id: $0.id, title: $0.title, source: listId) })
        guard anchor.id != item, anchor.parentId == parent else {
            throw RemindersChecks.usage("invalid_placement", "Choose a different sibling in the same list.")
        }
        return .init(beforeId: placement.beforeId != nil ? anchor.id : nil,
                     afterId: placement.afterId != nil ? anchor.id : nil)
    }
}

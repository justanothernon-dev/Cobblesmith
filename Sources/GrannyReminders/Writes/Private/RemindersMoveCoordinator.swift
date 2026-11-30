import CReminderKit
import Foundation
import GrannyCore

extension RemindersPublicWriteCoordinator {
    func move(_ request: ReminderMoveRequest) async throws -> RemindersWriteOutput {
        try await requireAccess()
        let target = try await resolveTarget(
            .init(
                targetId: request.targetId, matchTitle: request.matchTitle,
                list: request.fromList))
        let source = try await scopedList(target.listId)
        let destination = try await scopedList(request.toList, account: request.toAccount)
        guard source.id != destination.id else {
            throw RemindersPhase0.usage("same_list_move", "The Reminder is already in '\(destination.title)'.")
        }
        guard let privateStore else { throw RemindersPhase0.privateWriteUnavailable(["move"]) }
        return try await run { store in
            try privateStore.preflightCapabilities(.coreStoreReads)
            let item = try privateStore.reminderDetails(target)
            let from = try privateStore.listDetails(source)
            let dest = try privateStore.listDetails(destination)
            guard let account = from.accountId ?? from.account, account == (dest.accountId ?? dest.account) else {
                throw RemindersPhase0.usage("cross_account_move_unsupported", "Choose a list in the same account.")
            }
            let shared = from.shared || dest.shared || item.assignment != nil
            guard !shared || request.allowCopy else {
                throw RemindersPhase0.usage(
                    "allow_copy_required", "Moving a shared or assigned item needs --allow-copy.")
            }
            let clone = shared || item.parentId != nil || !item.subtasks.isEmpty || item.openSubtaskCount > 0
            try privateStore.preflightCapabilities(clone ? [.listReparent, .subtasks] : .listReparent)
            let section = try request.toSection.map {
                try privateStore.preflightCapabilities([.sections, .sectionMembership])
                return try Self.match($0, in: privateStore.sections(listId: dest.id), id: \.id, title: \.title).id
            }
            let method = clone ? "clone_delete" : "in_place"
            if request.dryRun {
                return output(
                    "move",
                    [
                        .init(
                            action: "move", status: "dry_run", id: item.id, listId: dest.id,
                            dryRun: true, moveMethod: method)
                    ], dryRun: true)
            }
            let subject = MoveSubject(item: item, publicId: target.id)
            if clone {
                return try cloneAndDelete(
                    subject, to: dest, section: section, store: store, privateStore: privateStore)
            }
            return try moveInPlace(
                subject, dest: dest, section: section, store: store, privateStore: privateStore
            )
        }
    }

    private struct MoveSubject {
        let item: ReminderRecord
        let publicId: String
    }

    private func moveInPlace(_ subject: MoveSubject, dest: ReminderListRecord, section: String?,
                             store: any RemindersPublicStore, privateStore: any RemindersPrivateStore)
        throws -> RemindersWriteOutput {
        let item = subject.item
        var moved: ReminderRecord
        do {
            moved = try store.moveReminderInPlace(id: subject.publicId, toListId: dest.id)
        } catch where Self.isPostDispatchUncertain(error) {
            return uncertain(action: "move", id: item.id, committed: [], failed: ["move"], error: error)
        }
        guard moved.id == subject.publicId || moved.id == item.id, moved.listId == dest.id else {
            return uncertain(action: "move", id: item.id, committed: ["move"], failed: ["readback"],
                             error: Self.moveMismatch)
        }
        if let section {
            do {
                let plan = PrivateReminderMutationPlan(reminderId: item.id, listId: dest.id, sectionId: section)
                let saved = try privateStore.applyReminderMutation(plan)
                try plan.verify(saved)
                moved = moved.merging(privateFields: saved)
            } catch {
                return uncertain(action: "move", id: item.id, committed: ["move"], failed: ["section"],
                                 error: error)
            }
        } else {
            // The public store answers with its own alias; read the destination back natively for the receipt.
            do {
                let native = try privateStore.reminderDetails(ReminderRecord(
                    id: item.id, title: moved.title, listId: dest.id, listTitle: dest.title
                ))
                guard native.id == item.id, native.listId == dest.id else { throw Self.moveMismatch }
                moved = moved.merging(privateFields: native)
            } catch {
                return uncertain(action: "move", id: item.id, committed: ["move"], failed: ["readback"],
                                 error: error)
            }
        }
        return output(
            "move",
            [
                .init(
                    action: "move", id: item.id, listId: dest.id, moveMethod: "in_place",
                    reminder: moved)
            ], dryRun: false)
    }

    private static var moveMismatch: GrannyError {
        GrannyError(code: "verification_mismatch", message: "Could not verify the entire destination tree.")
    }

    private func cloneAndDelete(
        _ subject: MoveSubject, to list: ReminderListRecord, section: String?,
        store: any RemindersPublicStore, privateStore: any RemindersPrivateStore
    )
        throws -> RemindersWriteOutput {
        let item = subject.item
        let clone: (newId: String, subtaskMap: [String: String])
        do {
            clone = try privateStore.cloneReminderTree(id: item.id, fromListId: item.listId, toListId: list.id)
        } catch let failure as NativeUncertainWrite {
            return uncertain(action: "move", id: failure.id, committed: [], failed: ["clone"],
                             error: failure.failure, previousId: item.id)
        }
        guard clone.newId != item.id, UUID(uuidString: clone.newId) != nil,
            Set(item.subtasks.map(\.id)).isSubset(of: Set(clone.subtaskMap.keys)),
            Set(clone.subtaskMap.values).count == clone.subtaskMap.count
        else {
            return uncertain(
                action: "move", id: clone.newId, committed: ["clone"], failed: ["clone_verification"],
                error: Self.moveMismatch, previousId: item.id
            )
        }
        if let section {
            do {
                let plan = PrivateReminderMutationPlan(reminderId: clone.newId, listId: list.id, sectionId: section)
                try plan.verify(privateStore.applyReminderMutation(plan))
            } catch {
                return uncertain(
                    action: "move", id: clone.newId, committed: ["clone"],
                    failed: ["section", "source_cleanup"], error: error, previousId: item.id
                )
            }
        }
        do {
            try store.deleteReminder(id: subject.publicId)
        } catch {
            let committed = section == nil ? ["clone"] : ["clone", "section"]
            return uncertain(
                action: "move", id: clone.newId, committed: committed, failed: ["source_cleanup"],
                error: error, previousId: item.id)
        }
        return output(
            "move",
            [
                .init(
                    action: "move", id: clone.newId, previousId: item.id, listId: list.id,
                    moveMethod: "clone_delete", subtaskIdMap: clone.subtaskMap)
            ], dryRun: false)
    }

    func normalizedPlacement(_ placement: ReminderPlacementSpec, item: String?, parent: String?,
                             listId: String, items: [ReminderRecord]) throws -> ReminderPlacementSpec {
        guard let raw = placement.beforeId ?? placement.afterId else { return placement }
        var index = RemindersSplitIdentityIndex(
            items: items.filter { $0.listId == listId }, privateStore: privateStore
        )
        let sibling = try index.reminder(id: raw)
        // Native ordering compares native sibling UUIDs, so the anchor leaves here as its native identifier.
        guard sibling.id != item, let anchor = try privateStore?.reminderDetails(sibling),
              anchor.id != item, anchor.parentId == parent else {
            throw RemindersPhase0.usage("invalid_placement", "Choose a different sibling in the same list.")
        }
        return .init(beforeId: placement.beforeId != nil ? anchor.id : nil,
                     afterId: placement.afterId != nil ? anchor.id : nil)
    }

    func reorder(_ request: ReminderReorderRequest) async throws -> RemindersWriteOutput {
        try request.placement.validate()
        try await requireAccess()
        let target = try await resolveTarget(
            .init(
                targetId: request.targetId, matchTitle: request.matchTitle,
                list: request.list))
        let placement = try await run { store in
            let parent = try privateStore?.reminderDetails(target).parentId
            return try normalizedPlacement(request.placement, item: target.id, parent: parent, listId: target.listId,
                                           items: store.reminders(includeCompleted: true))
        }
        return try await container("reorder", capability: .manualOrdering,
                                          dryRun: request.dryRun) { store, result in
            let order =
                request.dryRun
                ? nil
                : try store.reorderReminder(
                    id: target.id, listId: target.listId,
                    placement: placement)
            return result.receipt(id: target.id, title: target.title, order: order)
        }
    }
}

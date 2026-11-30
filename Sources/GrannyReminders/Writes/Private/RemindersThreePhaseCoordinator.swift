import CReminderKit
import Foundation
import GrannyCore

extension RemindersPublicWriteCoordinator {
    var policy: RemindersAccessPolicy { .init(config: config) }

    func scopedList(_ name: String, account: String? = nil) async throws -> ReminderListRecord {
        try policy.resolve(name, account: account, in: try await run { try $0.lists() })
    }

    func destination(_ request: ReminderCreateRequest) async throws -> ReminderListRecord? {
        if let raw = request.list { return try await scopedList(raw, account: request.account) }
        if let fallback = config?.defaultList {
            return try await scopedList(fallback.title, account: request.account ?? fallback.account)
        }
        if let parent = request.parentId {
            let items = try await run { try $0.reminders(includeCompleted: true) }
            return try await scopedList(RemindersWriteTargets.reminder(id: parent, in: items).listId)
        }
        if let id = try await run({ try $0.defaultListId() }) {
            return try await scopedList(id, account: request.account)
        }
        guard config?.lists == nil, config?.excludeLists?.isEmpty != false, request.account == nil else {
            throw RemindersPhase0.usage("list_required", "Specify a destination Reminder List.")
        }
        return nil
    }

    func commit(
        draft: ReminderReceiptDraft, plan: PrivateReminderMutationPlan?, fields: [String],
        publicWrite: @escaping @Sendable (any RemindersPublicStore) throws -> ReminderRecord
    ) async throws -> RemindersWriteOutput {
        try await run { store in
            let record: ReminderRecord
            do {
                record = try publicWrite(store)
            } catch let error as GrannyError where error.code == "reminder_save_unverified" {
                let savedId = error.nextCommand?.split(separator: " ").last.map(String.init) ?? ""
                return uncertain(
                    action: draft.action, id: savedId, committed: draft.changes.map(\.field),
                    failed: ["readback"] + fields, error: error
                )
            }
            var full = record
            if var plan, let privateStore {
                plan.reminderId = record.id
                plan.listId = record.listId
                do {
                    let saved = try privateStore.applyReminderMutation(plan)
                    try plan.verify(saved)
                    full = record.merging(privateFields: saved)
                } catch {
                    return uncertain(
                        action: draft.action, id: record.id, committed: draft.changes.map(\.field),
                        failed: fields, error: error)
                }
            }
            return output(draft.action, [draft.receipt(record: full, dryRun: false)], dryRun: false)
        }
    }

    func uncertain(
        action: String, id: String, committed: [String], failed: [String], error: any Error,
        previousId: String? = nil
    ) -> RemindersWriteOutput {
        let failure = (error as? NativeUncertainWrite)?.failure ?? RemindersRuntimeBridge.translateError(error)
        let receipt = ReminderWriteReceipt(
            action: action, status: "uncertain", id: id, previousId: previousId, retrySafe: false,
            moveMethod: previousId == nil ? nil : "clone_delete", committedFields: committed, failedFields: failed,
            nextCommand: action == "create" || action == "update" ? "granny reminders update \(id) ..." : nil,
            error: .init(code: failure.code, message: failure.message)
        )
        return output(action, [receipt], dryRun: false, exitCode: .runtimeOrUncertainFailure)
    }
}

extension ReminderRecord {
    func merging(privateFields value: Self) -> Self {
        Self(
            id: id, title: title, listId: listId, listTitle: listTitle, account: account,
            section: value.section, parentId: value.parentId, parentTitle: value.parentTitle,
            completed: completed, completionDate: completionDate, dueDate: dueDate, startDate: startDate,
            allDay: allDay, priority: priority, flagged: value.flagged, urgent: value.urgent, notes: notes,
            notesTruncated: notesTruncated, url: url, richLinks: value.richLinks, tags: value.tags,
            subtasks: value.subtasks, openSubtaskCount: value.openSubtaskCount,
            earlyReminders: value.earlyReminders,
            alarms: alarms, recurrence: recurrence, messagingHandles: value.messagingHandles,
            assignment: value.assignment, attachments: value.attachments, deepLink: deepLink)
    }
}

extension ReminderPlacementSpec {
    func resolving<T>(target: String, in records: [T], id: KeyPath<T, String>, title: KeyPath<T, String>)
        throws -> ReminderPlacementSpec {
        guard let raw = beforeId ?? afterId else { return self }
        let anchor = try RemindersPublicWriteCoordinator.match(raw, in: records, id: id, title: title)[keyPath: id]
        guard anchor != target else { throw RemindersPhase0.usage("invalid_placement", "Choose a different sibling.") }
        return .init(beforeId: beforeId == nil ? nil : anchor, afterId: afterId == nil ? nil : anchor)
    }

    func validate() throws {
        guard [first, last, beforeId != nil, afterId != nil].filter({ $0 }).count == 1 else {
            throw RemindersPhase0.usage("invalid_placement", "Select exactly one of first, last, before or after.")
        }
    }
}

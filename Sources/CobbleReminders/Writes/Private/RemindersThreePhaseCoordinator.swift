import CReminderKit
import Foundation
import SmithCore

/// The public fields were saved and verified, but a native mutation cannot safely be addressed.
struct SavedReminderWithoutIdentity: Error {
    let failure: SmithError
}

extension RemindersPublicWriteCoordinator {
    static let postDispatchUncertainCodes: Set<String> = [
        "reminders_write_uncertain", "reminder_save_unverified", "uncertain_write"
    ]

    static func isPostDispatchUncertain(_ error: any Error) -> Bool {
        if error is NativeUncertainWrite { return true }
        guard let smithError = error as? SmithError else { return false }
        return postDispatchUncertainCodes.contains(smithError.code)
    }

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
            let item = try await resolveTarget(.init(targetId: parent, account: request.account))
            return try await scopedList(item.publicRecord.listId)
        }
        if let id = try await run({ try $0.defaultListId() }) {
            return try await scopedList(id, account: request.account)
        }
        guard config?.lists == nil, config?.excludeLists?.isEmpty != false, request.account == nil else {
            throw RemindersChecks.usage("list_required", "Specify a destination Reminder List.")
        }
        return nil
    }

    func commit(
        draft: ReminderReceiptDraft,
        plan: PrivateReminderMutationPlan?,
        fields: [String],
        preserveTriggersFrom: ReminderRecord? = nil,
        publicWrite: @escaping @Sendable (any RemindersPublicStore) throws
            -> (record: ReminderRecord, nativeId: String?)
    ) async throws -> RemindersWritePage {
        try await run { store in
            let priorDetails = try preserveTriggersFrom.map { try privateStore?.checkedDetails($0) ?? $0 }
            let saved: (record: ReminderRecord, nativeId: String?)
            do {
                saved = try publicWrite(store)
            } catch let error as SavedReminderWithoutIdentity {
                return uncertain(action: draft.action, id: "", committed: draft.publicFields,
                                 failed: fields.isEmpty ? ["readback"] : fields, error: error.failure)
            } catch let error as SmithError where Self.postDispatchUncertainCodes.contains(error.code) {
                // A failed create has no returned record. An identifier in an adapter hint
                // cannot establish that a visible native Reminder is the one just created.
                let canonicalId = draft.nativeId ?? priorDetails?.id ?? ""
                let failed = draft.publicFields + fields
                    + unprovenTriggerFields(prior: priorDetails, canonicalId: canonicalId)
                return uncertain(
                    action: draft.action,
                    id: canonicalId,
                    committed: [],
                    failed: failed.isEmpty ? ["readback"] : failed,
                    error: error
                )
            } catch let error as NativeUncertainWrite {
                return uncertain(
                    action: draft.action, id: error.id, committed: [],
                    failed: draft.publicFields + fields, error: error
                )
            }
            var savedDraft = draft
            savedDraft.nativeId = saved.nativeId ?? draft.nativeId
            return completePhase2(
                record: saved.record, draft: savedDraft, plan: plan, fields: fields, priorDetails: priorDetails
            )
        }
    }

    /// After an uncertain public save, inspects the Reminder and restores triggers the save dropped. Returns
    /// `trigger_preservation` when restoring fails, or when a Reminder that carried Early Reminders or messaging
    /// handles cannot be inspected at all, so the receipt never implies those triggers survived.
    private func unprovenTriggerFields(prior: ReminderRecord?, canonicalId: String) -> [String] {
        guard let prior else { return [] }
        let probe = ReminderRecord(
            id: canonicalId, title: prior.title, listId: prior.listId,
            listTitle: prior.listTitle, dueDate: prior.dueDate
        )
        guard let privateStore, !canonicalId.isEmpty, let afterPublic = try? privateStore.checkedDetails(probe) else {
            let noTriggers = (prior.earlyReminders ?? []).isEmpty && (prior.messagingHandles ?? []).isEmpty
            return noTriggers ? [] : ["trigger_preservation"]
        }
        var recoveryPlan: PrivateReminderMutationPlan?
        var recoveryFields: [String] = []
        restoreDroppedTriggers(
            into: &recoveryPlan, fields: &recoveryFields, record: probe, prior: prior, afterPublic: afterPublic
        )
        if let toRestore = recoveryPlan, (try? privateStore.applyReminderMutation(toRestore)) == nil {
            return ["trigger_preservation"]
        }
        return []
    }

    private func completePhase2(
        record: ReminderRecord,
        draft: ReminderReceiptDraft,
        plan: PrivateReminderMutationPlan?,
        fields: [String],
        priorDetails: ReminderRecord?
    ) -> RemindersWritePage {
        guard let privateStore else {
            let saved = record.merging(privateFields: record, nativeId: draft.nativeId)
            return output(draft.action, [draft.receipt(record: saved, dryRun: false)], dryRun: false)
        }
        var effectivePlan = plan
        var effectiveFields = fields
        let nativeId: String?
        do {
            nativeId = try draft.nativeId
                ?? privateStore.resolveCanonicalAndAliasIds(record.id, listId: record.listId)?.nativeId
        } catch {
            return uncertain(action: draft.action, id: "", committed: draft.publicFields,
                             failed: fields.isEmpty ? ["readback"] : fields, error: error)
        }
        var full = record.merging(privateFields: record, nativeId: nativeId)
        do {
            if let prior = priorDetails {
                let afterPublic = try privateStore.checkedDetails(full)
                full = record.merging(privateFields: afterPublic)
                restoreDroppedTriggers(
                    into: &effectivePlan, fields: &effectiveFields, record: full,
                    prior: prior, afterPublic: afterPublic
                )
            }
            if var toApply = effectivePlan {
                toApply.reminderId = full.id
                toApply.listId = record.listId
                let saved = try privateStore.applyReminderMutation(toApply)
                try toApply.verify(saved)
                full = record.merging(privateFields: saved)
            }
            return output(draft.action, [draft.receipt(record: full, dryRun: false)], dryRun: false)
        } catch {
            let nativeId = (error as? NativeUncertainWrite)?.id ?? full.id
            let failed = effectiveFields.isEmpty ? ["readback"] : effectiveFields
            return uncertain(
                action: draft.action, id: nativeId, committed: draft.publicFields,
                failed: failed, error: error
            )
        }
    }

    private func restoreDroppedTriggers(
        into plan: inout PrivateReminderMutationPlan?,
        fields: inout [String],
        record: ReminderRecord,
        prior: ReminderRecord,
        afterPublic: ReminderRecord
    ) {
        let priorEarly = prior.earlyReminders ?? []
        let afterEarly = afterPublic.earlyReminders ?? []
        if !priorEarly.isEmpty,
           record.dueDate != nil,
           plan?.earlyReminder == nil,
           plan?.clearEarlyReminder != true,
           afterEarly != priorEarly {
            if plan == nil { plan = .init(reminderId: record.id, listId: record.listId) }
            plan?.restoreEarlyReminders = priorEarly
            if !fields.contains("early reminder") { fields.append("early reminder") }
        }
        let priorHandles = prior.messagingHandles ?? []
        let afterHandles = afterPublic.messagingHandles ?? []
        if !priorHandles.isEmpty,
           plan?.clearMessagingContact != true,
           (plan?.messagingPhones.isEmpty ?? true) && (plan?.messagingEmails.isEmpty ?? true),
           Set(afterHandles) != Set(priorHandles) {
            if plan == nil { plan = .init(reminderId: record.id, listId: record.listId) }
            plan?.messagingPhones = priorHandles.filter { !$0.contains("@") }
            plan?.messagingEmails = priorHandles.filter { $0.contains("@") }
            if !fields.contains("messaging contact") { fields.append("messaging contact") }
        }
    }

    func uncertain(
        action: String, id: String, committed: [String], failed: [String], error: any Error,
        previousId: String? = nil
    ) -> RemindersWritePage {
        let failure = (error as? NativeUncertainWrite)?.failure ?? RemindersRuntimeBridge.translateError(error)
        let nextCommand: String?
        if action == "create" || action == "update" {
            nextCommand = id.isEmpty ? "cobble reminders lists" : "cobble reminders update \(id) ..."
        } else if action == "move" {
            // Recovery from any uncertain move starts with a read, even when only source cleanup failed.
            let targetId = id.isEmpty ? (previousId ?? "") : id
            nextCommand = targetId.isEmpty ? nil : "cobble reminders get \(targetId)"
        } else {
            nextCommand = failure.nextCommand
        }
        let receipt = ReminderWriteReceipt(
            action: action, status: "uncertain", id: id.isEmpty ? nil : id, previousId: previousId, retrySafe: false,
            moveMethod: previousId == nil ? nil : "clone_delete", committedFields: committed, failedFields: failed,
            nextCommand: nextCommand,
            error: .init(code: failure.code, message: failure.message)
        )
        return output(action, [receipt], dryRun: false, exitCode: .runtimeOrUncertainFailure)
    }
}

extension ReminderRecord {
    func merging(privateFields value: Self, nativeId: String? = nil) -> Self {
        let canonicalId = nativeId ?? (value.id.isEmpty ? id : value.id)
        return Self(
            id: canonicalId, title: title, listId: listId, listTitle: listTitle, account: account,
            section: value.section, parentId: value.parentId, parentTitle: value.parentTitle,
            completed: completed == true, completionDate: completionDate, dueDate: dueDate, startDate: startDate,
            allDay: allDay == true, priority: priority, flagged: value.flagged == true, urgent: value.urgent == true,
            notes: notes, notesTruncated: notesTruncated == true, url: url, richLinks: value.richLinks ?? [],
            tags: value.tags ?? [], subtasks: value.subtasks ?? [], openSubtaskCount: value.openSubtaskCount ?? 0,
            earlyReminders: value.earlyReminders ?? [],
            alarms: alarms ?? [], recurrence: recurrence, messagingHandles: value.messagingHandles ?? [],
            assignment: value.assignment, attachments: value.attachments ?? [],
            deepLink: RemindersIdentifier.reminderDeepLink(for: canonicalId))
    }
}

extension ReminderPlacementSpec {
    func resolving<T>(target: String, in records: [T], id: KeyPath<T, String>, title: KeyPath<T, String>)
        throws -> ReminderPlacementSpec {
        guard let raw = beforeId ?? afterId else { return self }
        let anchor = try RemindersPublicWriteCoordinator.match(raw, in: records, id: id, title: title)[keyPath: id]
        guard anchor != target else { throw RemindersChecks.usage("invalid_placement", "Choose a different sibling.") }
        return .init(beforeId: beforeId == nil ? nil : anchor, afterId: afterId == nil ? nil : anchor)
    }

    func validate() throws {
        guard [first, last, beforeId != nil, afterId != nil].filter({ $0 }).count == 1 else {
            throw RemindersChecks.usage("invalid_placement", "Select exactly one of first, last, before or after.")
        }
    }
}

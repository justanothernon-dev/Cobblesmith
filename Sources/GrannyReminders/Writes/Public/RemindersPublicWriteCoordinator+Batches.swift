import Foundation
import GrannyCore

/// Plural `complete`, `uncomplete`, or `delete` targets resolved in Phase 0.
struct ReminderBatchRequest: Sendable {
    let action: String
    let targets: [String]
    let matchTitle: String?
    let list: String?
    let dryRun: Bool
}

extension RemindersPublicWriteCoordinator {
    typealias BatchStep = @Sendable (any RemindersPublicStore, String, ReminderRecord) throws -> ReminderWriteReceipt

    func setCompleted(_ request: ReminderBatchRequest, completed: Bool) async throws -> RemindersWriteOutput {
        try await batch(request, change: { item in
            ReminderFieldChange(field: "completed", before: String(item.completed), after: String(completed))
        }, perform: { store, writeId, item in
            let readback = try store.setCompletedWithReadback(id: writeId, completed: completed, previous: item)
            let updated = readback.saved.merging(privateFields: readback.saved, nativeId: item.id)
            let changes = ReminderChanges.completion(completed, before: readback.before, saved: updated)
            return Self.itemReceipt(request.action, updated, changes: changes)
        })
    }

    func delete(_ request: ReminderBatchRequest) async throws -> RemindersWriteOutput {
        try await batch(request, change: { _ in
            ReminderFieldChange(field: "deleted", before: "false", after: "true")
        }, perform: { store, writeId, canonical in
            try store.deleteReminder(id: writeId)
            return Self.itemReceipt(request.action, canonical, deleted: true, changes: [.init(
                field: "deleted", before: "false", after: "true"
            )])
        })
    }

    private func batch(
        _ request: ReminderBatchRequest,
        change: (ReminderRecord) -> ReminderFieldChange,
        perform: @escaping BatchStep
    ) async throws -> RemindersWriteOutput {
        try RemindersPhase0.conflict([(!request.targets.isEmpty, request.matchTitle != nil)], request.action)
        guard !request.targets.isEmpty || request.matchTitle != nil else {
            throw RemindersPhase0.usage("target_required", "Pass at least one Reminder identifier or --title.")
        }
        try await requireAccess()
        let resolved = try await resolveBatch(request)
        if let guardFailure = resolved.compactMap({ entry -> GrannyError? in
            if case let .failure(err) = entry.1, err.exitCode == .permissionOrGuardBlocked { return err }
            return nil
        }).first {
            throw guardFailure
        }
        if resolved.count == 1, case let .failure(error) = resolved[0].1 { throw error }
        var receipts: [ReminderWriteReceipt] = []
        for (raw, result) in resolved {
            switch result {
            case let .failure(error):
                receipts.append(Self.failedReceipt(request.action, id: raw, error: error))
            case let .success(target) where request.dryRun:
                let item = target.nativeRecord
                receipts.append(Self.itemReceipt(request.action, item, dryRun: true, changes: [change(item)]))
            case let .success(target):
                let field = change(target.publicRecord).field
                let receipt = try await performBatchItem(target, action: request.action, field: field,
                                                         single: resolved.count == 1, perform: perform)
                receipts.append(receipt)
            }
        }
        return output(request.action, receipts, dryRun: request.dryRun)
    }

    private func performBatchItem(_ target: ResolvedReminderTarget, action: String, field: String,
                                  single: Bool, perform: @escaping BatchStep) async throws -> ReminderWriteReceipt {
        try await run { store in
            let canonical = target.nativeRecord
            do {
                return try perform(store, store.writeIdentifier(for: target.publicRecord), canonical)
            } catch {
                let failure = RemindersRuntimeBridge.translateError(error)
                if Self.isPostDispatchUncertain(error) {
                    return Self.failedReceipt(action, id: canonical.id, error: failure, failed: field)
                }
                if single { throw failure }
                return Self.failedReceipt(action, id: canonical.id, error: failure)
            }
        }
    }

    private func resolveBatch(_ request: ReminderBatchRequest) async throws
        -> [(String, Result<ResolvedReminderTarget, GrannyError>)] {
        let items = try await run { try $0.reminders(includeCompleted: true) }
        if let title = request.matchTitle {
            var listId: String?
            if let list = request.list {
                listId = try await scopedList(list).id
            }
            let visible = items.filter {
                listId != nil || policy.allows(.init(id: $0.listId, title: $0.listTitle, account: $0.account))
            }
            let item = try RemindersWriteTargets.reminder(
                id: nil,
                title: title,
                listId: listId,
                completedState: request.action == "uncomplete",
                in: visible
            )
            try policy.requireAllowed(.init(id: item.listId, title: item.listTitle, account: item.account))
            return try await run { _ in
                let index = RemindersSplitIdentityIndex(items: items, privateStore: privateStore)
                return [(title, .success(try index.target(for: item)))]
            }
        }
        return try await run { _ in
            var seen: [String: Set<String>] = [:]
            var index = RemindersSplitIdentityIndex(items: items, privateStore: privateStore)
            return request.targets.compactMap { raw in
                do {
                    let target = try index.reminder(id: raw)
                    let item = target.publicRecord
                    try policy.requireAllowed(.init(id: item.listId, title: item.listTitle, account: item.account))
                    return seen[item.listId, default: []].insert(item.id).inserted ? (raw, .success(target)) : nil
                } catch {
                    return (raw, .failure(RemindersRuntimeBridge.translateError(error)))
                }
            }
        }
    }

    static func itemReceipt(
        _ action: String,
        _ item: ReminderRecord,
        dryRun: Bool = false,
        deleted: Bool? = nil,
        changes: [ReminderFieldChange]
    ) -> ReminderWriteReceipt {
        ReminderWriteReceipt(
            action: action, status: dryRun ? "dry_run" : "verified", id: item.id, title: item.title,
            listId: item.listId, listTitle: item.listTitle, account: item.account, dryRun: dryRun,
            deleted: deleted, changes: changes, reminder: dryRun || deleted == true ? nil : item
        )
    }

    static func failedReceipt(
        _ action: String, id: String, error: GrannyError, failed: String? = nil
    ) -> ReminderWriteReceipt {
        ReminderWriteReceipt(
            action: action,
            status: failed == nil ? "failed" : "uncertain",
            id: id,
            retrySafe: failed == nil ? nil : false,
            failedFields: failed.map { [$0] } ?? [],
            nextCommand: failed == nil ? nil : "granny reminders get \(id)",
            error: ReminderInlineError(code: error.code, message: error.message)
        )
    }
}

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
    typealias BatchStep = @Sendable (any RemindersPublicStore, ReminderRecord) throws -> ReminderWriteReceipt

    func setCompleted(_ request: ReminderBatchRequest, completed: Bool) async throws -> RemindersWriteOutput {
        try await batch(request, change: { item in
            ReminderFieldChange(field: "completed", before: String(item.completed), after: String(completed))
        }, perform: { store, item in
            let updated = canonicalized(try store.setCompleted(id: item.id, completed: completed))
            return Self.itemReceipt(request.action, updated, change: ReminderFieldChange(
                field: "completed", before: String(item.completed), after: String(completed)
            ))
        })
    }

    func delete(_ request: ReminderBatchRequest) async throws -> RemindersWriteOutput {
        try await batch(request, change: { _ in
            ReminderFieldChange(field: "deleted", before: "false", after: "true")
        }, perform: { store, item in
            let canonical = canonicalized(item)
            try store.deleteReminder(id: item.id)
            return Self.itemReceipt(request.action, canonical, deleted: true, change: ReminderFieldChange(
                field: "deleted", before: "false", after: "true"
            ))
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
            case let .success(item) where request.dryRun:
                receipts.append(Self.itemReceipt(request.action, item, dryRun: true, change: change(item)))
            case let .success(item):
                do {
                    receipts.append(try await run { try perform($0, item) })
                } catch {
                    let uncertain = Self.isPostDispatchUncertain(error)
                    let failure = RemindersRuntimeBridge.translateError(error)
                    if resolved.count == 1 && !uncertain { throw failure }
                    receipts.append(Self.failedReceipt(request.action, id: item.id, error: failure,
                                                       uncertain: uncertain))
                }
            }
        }
        return output(request.action, receipts, dryRun: request.dryRun)
    }

    private func resolveBatch(_ request: ReminderBatchRequest) async throws
        -> [(String, Result<ReminderRecord, GrannyError>)] {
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
            return [(title, .success(item))]
        }
        return try await run { _ in
            var seen = Set<String>()
            return request.targets.compactMap { raw in
                do {
                    let item: ReminderRecord
                    do {
                        item = try RemindersWriteTargets.reminder(id: raw, in: items)
                    } catch let error as GrannyError where error.code == "not_found" {
                        guard let resolved = try? privateStore?.resolveCanonicalAndAliasIds(raw, listId: nil),
                              let alias = resolved.aliasId else { throw error }
                        item = try RemindersWriteTargets.reminder(id: alias, in: items)
                    }
                    try policy.requireAllowed(.init(id: item.listId, title: item.listTitle, account: item.account))
                    return seen.insert(item.id).inserted ? (raw, .success(item)) : nil
                } catch {
                    return (raw, .failure(RemindersRuntimeBridge.translateError(error)))
                }
            }
        }
    }

    func canonicalized(_ item: ReminderRecord) -> ReminderRecord {
        guard let resolved = try? privateStore?.resolveCanonicalAndAliasIds(item.id, listId: item.listId),
              resolved.nativeId != item.id else { return item }
        return item.merging(privateFields: .init(
            id: resolved.nativeId, title: item.title, listId: item.listId, listTitle: item.listTitle
        ))
    }

    static func itemReceipt(
        _ action: String,
        _ item: ReminderRecord,
        dryRun: Bool = false,
        deleted: Bool? = nil,
        change: ReminderFieldChange
    ) -> ReminderWriteReceipt {
        ReminderWriteReceipt(
            action: action, status: dryRun ? "dry_run" : "verified", id: item.id, title: item.title,
            listId: item.listId, listTitle: item.listTitle, account: item.account, dryRun: dryRun,
            deleted: deleted, changes: [change], reminder: dryRun || deleted == true ? nil : item
        )
    }

    static func failedReceipt(
        _ action: String, id: String, error: GrannyError, uncertain: Bool = false
    ) -> ReminderWriteReceipt {
        ReminderWriteReceipt(
            action: action,
            status: uncertain ? "uncertain" : "failed",
            id: id,
            retrySafe: uncertain ? false : nil,
            nextCommand: uncertain ? (error.nextCommand ?? "granny reminders get \(id)") : nil,
            error: ReminderInlineError(code: error.code, message: error.message)
        )
    }
}

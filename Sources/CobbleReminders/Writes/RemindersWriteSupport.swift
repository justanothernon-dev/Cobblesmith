import Foundation
import SmithCore

/// A `ReminderKit` save was acknowledged but its fresh readback failed, so the outcome is an Uncertain Write.
struct NativeUncertainWrite: Error {
    let id: String
    let failure: SmithError
}

extension RemindersWriteService {
    var policy: RemindersAccessPolicy { .init(config: config) }

    func requireAccess() throws {
        let status = permissions()
        guard status == .granted else {
            throw SmithError(
                code: "reminders_permission_required", message: "Reminders full access is required to make changes.",
                exitCode: .permissionOrGuardBlocked, missingPermission: "reminders", status: status.rawValue,
                remediation: "Run cobble authorize, or allow Full Access in System Settings > Privacy & Security > "
                    + "Reminders."
            )
        }
    }

    /// Runs one synchronous commit on the serial actor that confines the store.
    func run<Value: Sendable>(
        _ body: @escaping @Sendable (any RemindersStore) throws -> Value
    ) async throws -> Value {
        let store = store
        return try await actor.runSynchronously { try body(store) }
    }

    func resolveLocation(_ input: ReminderLocationInput?) async throws -> ReminderAlarmRecord? {
        guard let input else { return nil }
        try LocationInputGuard.validate(input)
        return RemindersChecks.locationAlarm(try await geocoder.resolveGeofence(input))
    }

    func output(_ receipts: [ReminderWriteReceipt], exitCode: SmithExitCode = .success) -> RemindersWritePage {
        let hasFailure = exitCode != .success
            || receipts.contains { $0.status == "failed" || $0.status == "uncertain" }
        return SmithPage(outcome: SmithOutcome(), results: receipts, hasBatchPartialFailure: hasFailure)
    }

    func uncertain(
        action: String, id: String, committed: [String] = [], failed: [String], error: any Error
    ) -> RemindersWritePage {
        let failure = (error as? NativeUncertainWrite)?.failure ?? RemindersRuntimeBridge.translateError(error)
        let nextCommand: String?
        switch action {
        case "create", "update", "move":
            nextCommand = id.isEmpty ? "cobble reminders sidebar --kind lists" : "cobble reminders get \(id)"
        default:
            nextCommand = failure.nextCommand
        }
        let receipt = ReminderWriteReceipt(
            action: action, status: "uncertain", id: id.isEmpty ? nil : id, retrySafe: false,
            committedFields: committed, failedFields: failed, nextCommand: nextCommand,
            error: .init(code: failure.code, message: failure.message)
        )
        return output([receipt], exitCode: .runtimeOrUncertainFailure)
    }

    /// Checks access, then runs one container write on the actor, reporting an acknowledged save whose readback
    /// failed as an Uncertain Write.
    func container(
        _ action: String,
        _ body: @escaping @Sendable (any RemindersStore) throws -> ReminderWriteReceipt
    ) async throws -> RemindersWritePage {
        try requireAccess()
        return try await run { store in
            do {
                return output([try body(store)])
            } catch let uncertainWrite as NativeUncertainWrite {
                return uncertain(action: action, id: uncertainWrite.id, failed: [action], error: uncertainWrite)
            }
        }
    }

    static func reminderReceipt(
        _ action: String, _ item: ReminderRecord, deleted: Bool? = nil, schedule: ReminderMutationSpec? = nil,
        changes: [ReminderFieldChange], recurringAdvanced: (previous: String?, next: String?)? = nil
    ) -> ReminderWriteReceipt {
        ReminderWriteReceipt(
            action: action, id: item.id, title: item.title, listId: item.listId, listTitle: item.listTitle,
            account: item.account, deleted: deleted, due: item.dueDate, dueWeekday: schedule?.due?.weekday,
            start: item.startDate, startWeekday: schedule?.start?.weekday, changes: changes,
            recurringAdvanced: recurringAdvanced != nil, previousDueDate: recurringAdvanced?.previous,
            nextDueDate: recurringAdvanced?.next, reminder: deleted == true ? nil : item
        )
    }

    /// Runs a single-target write once per distinct target. One target reports its own errors; several report
    /// per-item failed receipts (exit 5), except permission and guard failures, which stop the batch.
    func eachTarget(
        _ targets: [String], action: String, _ body: (String) async throws -> RemindersWritePage
    ) async throws -> RemindersWritePage {
        // The same Reminder spelled twice (case, or URI vs UUID) runs once.
        var seen: Set<String> = []
        let distinct = targets.filter { seen.insert(RemindersIdentifier.normalizeUUID($0) ?? $0.uppercased()).inserted }
        guard let first = distinct.first else {
            throw RemindersChecks.usage("target_required", "Pass at least one Reminder identifier.")
        }
        guard distinct.count > 1 else { return try await body(first) }
        var receipts: [ReminderWriteReceipt] = []
        for raw in distinct {
            do {
                receipts += try await body(raw).results
            } catch {
                let failure = RemindersRuntimeBridge.translateError(error)
                if failure.exitCode == .permissionOrGuardBlocked { throw failure }
                receipts.append(Self.failedReceipt(action, id: raw, error: failure))
            }
        }
        return output(receipts)
    }

    /// Resolves a Reminder List by UUID with one targeted fetch, or by case-insensitive title within the account.
    func scopedList(_ raw: String, account: String?, in store: any RemindersStore) throws -> ReminderListRecord {
        let target = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { throw RemindersNotFound.list("An empty Reminder List identifier names no list.") }
        guard let uuid = RemindersIdentifier.normalizeUUID(target) else {
            return try scopedList(target, account: account, among: store.lists())
        }
        guard let list = try store.list(id: uuid),
              Self.matchesAccount(account, name: list.account, id: list.accountId)
        else { throw RemindersNotFound.list("No Reminder List has identifier \(target).") }
        try policy.requireAllowed(list)
        return list
    }

    /// Resolves a Reminder List by title or UUID among already fetched lists.
    func scopedList(
        _ raw: String, account: String?, among lists: [ReminderListRecord]
    ) throws -> ReminderListRecord {
        let target = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { throw RemindersNotFound.list("An empty Reminder List identifier names no list.") }
        let matches = try Self.accountLists(account, in: lists).filter {
            RemindersAccessPolicy.matches(target, title: $0.title, id: $0.id)
        }
        guard let list = matches.first else { throw RemindersNotFound.list("No Reminder List is named '\(target)'.") }
        guard matches.count == 1 else {
            throw SmithError(
                code: "ambiguous_target", message: "\(matches.count) Reminder Lists are named '\(target)'.",
                exitCode: .ambiguousTarget, hint: "Pass --account or a list identifier.",
                candidates: matches.map { SmithCandidate(id: $0.id, title: $0.title, source: $0.account ?? "") }
            )
        }
        try policy.requireAllowed(list)
        return list
    }

    /// Resolves distinct child Reminder Lists with a single list fetch.
    func listIds(_ names: [String], account: String?, in store: any RemindersStore) throws -> [String] {
        guard !names.isEmpty else { return [] }
        let lists = try store.lists()
        let ids = try names.map { try scopedList($0, account: account, among: lists).id }
        guard Set(ids).count == ids.count else {
            throw RemindersChecks.usage("duplicate_list", "Duplicate child list.")
        }
        return ids
    }

    /// Lists in the named account, matched case-insensitively by name or by account UUID.
    static func accountLists(_ account: String?, in lists: [ReminderListRecord]) throws -> [ReminderListRecord] {
        guard let account else { return lists }
        let matched = lists.filter { matchesAccount(account, name: $0.account, id: $0.accountId) }
        guard !matched.isEmpty else { throw RemindersNotFound.account(account) }
        return matched
    }

    static func matchesAccount(_ account: String?, name: String?, id: String? = nil) -> Bool {
        guard let account = account?.trimmingCharacters(in: .whitespacesAndNewlines) else { return true }
        if name?.caseInsensitiveCompare(account) == .orderedSame { return true }
        guard let uuid = RemindersIdentifier.normalizeUUID(account), let id else { return false }
        return RemindersIdentifier.normalizeUUID(id) == uuid
    }

    /// Resolves a Section by UUID or title inside one Reminder List.
    func section(_ raw: String, listId: String, in store: any RemindersStore) throws -> ReminderSectionSummary {
        try RemindersChecks.match(
            raw, in: store.sections(listId: listId), id: \.id, title: \.title,
            notFound: RemindersNotFound.section("No Section named '\(raw)' is in this Reminder List."))
    }

    /// Resolves a List Group by UUID or title, optionally within one account, checking its lists are in scope.
    func group(_ target: String, account: String? = nil, in store: any RemindersStore) throws -> ReminderGroupRecord {
        let groups = try store.groups().filter { Self.matchesAccount(account, name: $0.account, id: $0.accountId) }
        let group = try RemindersChecks.match(
            target, in: groups, id: \.id, title: \.title,
            notFound: RemindersNotFound.group("No List Group is named '\(target)'."))
        if policy.restrictsLists {
            let lists = try store.lists()
            for child in group.childListIds ?? [] { _ = try scopedList(child, account: nil, among: lists) }
        }
        return group
    }
}

extension ReminderPlacementSpec {
    func resolving<T>(target: String, in records: [T], id: KeyPath<T, String>, title: KeyPath<T, String>)
        throws -> ReminderPlacementSpec {
        guard let raw = beforeId ?? afterId else { return self }
        let anchor = try RemindersChecks.match(raw, in: records, id: id, title: title)[keyPath: id]
        guard anchor != target else { throw RemindersChecks.usage("invalid_placement", "Choose a different sibling.") }
        return .init(beforeId: beforeId == nil ? nil : anchor, afterId: afterId == nil ? nil : anchor)
    }

    func validate() throws {
        guard [first, last, beforeId != nil, afterId != nil].filter({ $0 }).count == 1 else {
            throw RemindersChecks.usage("invalid_placement", "Select exactly one of first, last, before or after.")
        }
    }
}

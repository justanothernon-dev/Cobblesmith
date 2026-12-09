import Foundation
import SmithCore

/// A Reminder named by UUID, deep link, 8+ hex prefix, or exact title, optionally scoped to one list.
struct ReminderTargetQuery: Sendable {
    var id: String?
    var title: String?
    /// A list title or UUID the caller supplied to narrow the lookup.
    var list: String?
    /// An already resolved list UUID that narrows the lookup.
    var listId: String?
    var account: String?
    /// `uncomplete --title` matches completed Reminders; every other title lookup matches open ones.
    var completedTitle = false
}

/// A lightweight candidate tagged with its list title for ambiguity reports.
private struct ScopedCandidate {
    let candidate: ReminderCandidate
    let listTitle: String
}

/// Target lookup in three tiers so UUID and list-scoped writes never scan the store:
/// a full UUID or deep link fetches that Reminder directly; a title or 8+ hex prefix fetches lightweight candidates
/// from the named list (or every list in scope) and hydrates only the single match.
extension RemindersWriteService {
    func target(_ query: ReminderTargetQuery, in store: any RemindersStore) throws -> ReminderRecord {
        if query.id != nil && query.title != nil {
            throw RemindersChecks.usage("conflicting_flags", "Pass either a Reminder identifier or --title, not both.")
        }
        let scope = try listScope(query, in: store)
        let record: ReminderRecord
        if let raw = query.id {
            let parsed = try RemindersIdentifier.Query(raw)
            if let exact = parsed.exact {
                guard let found = try store.reminder(id: exact, listId: scope?.id) else {
                    throw RemindersNotFound.reminder("No Reminder has identifier \(raw).")
                }
                record = found
            } else {
                // Prefixes always include completed Reminders so a shared prefix still reports ambiguity.
                let pool = try candidates(scope: scope, account: query.account, includeCompleted: true, in: store)
                record = try hydrate(pool.filter { parsed.matches($0.candidate.id) }, label: "identifier \(raw)",
                                     in: store)
            }
        } else {
            guard let title = query.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
                throw RemindersChecks.usage("target_required", "Pass a Reminder identifier or --title.")
            }
            let state = query.completedTitle
            let pool = try candidates(scope: scope, account: query.account, includeCompleted: state, in: store)
            let matches = pool.filter { $0.candidate.title == title && $0.candidate.completed == state }
            record = try hydrate(matches, label: "\(state ? "completed" : "open") title '\(title)'", in: store)
        }
        if let account = query.account, scope == nil {
            let owningList = try store.list(id: record.listId)
            guard Self.matchesAccount(account, name: record.account, id: owningList?.accountId) else {
                throw RemindersNotFound.reminder("The Reminder is not in account '\(account)'.")
            }
        }
        try policy.requireAllowed(.init(id: record.listId, title: record.listTitle, account: record.account))
        return record
    }

    private func listScope(_ query: ReminderTargetQuery, in store: any RemindersStore) throws -> ReminderListRecord? {
        if let id = query.listId {
            guard let list = try store.list(id: id) else { throw RemindersNotFound.list() }
            return list
        }
        return try query.list.map { try scopedList($0, account: query.account, in: store) }
    }

    private func candidates(
        scope: ReminderListRecord?, account: String?, includeCompleted: Bool, in store: any RemindersStore
    ) throws -> [ScopedCandidate] {
        let lists = try scope.map { [$0] } ?? Self.accountLists(account, in: store.lists()).filter(policy.allows)
        return try lists.flatMap { list in
            try store.reminderCandidates(inListId: list.id, includeCompleted: includeCompleted).map {
                ScopedCandidate(candidate: $0, listTitle: list.title)
            }
        }
    }

    private func hydrate(
        _ matches: [ScopedCandidate], label: String, in store: any RemindersStore
    ) throws -> ReminderRecord {
        guard let match = matches.first else { throw RemindersNotFound.reminder("No Reminder matches \(label).") }
        guard matches.count == 1 else {
            throw SmithError(
                code: "ambiguous_target", message: "\(matches.count) Reminders match \(label).",
                exitCode: .ambiguousTarget, hint: "Pass one of the candidate identifiers instead.",
                candidates: matches.map {
                    SmithCandidate(id: $0.candidate.id, title: $0.candidate.title, source: $0.listTitle)
                })
        }
        guard let record = try store.reminder(id: match.candidate.id, listId: match.candidate.listId) else {
            throw RemindersNotFound.reminder("No Reminder matches \(label).")
        }
        return record
    }
}

import Foundation
import SmithCore

/// Phase 0 target resolution for Reminders and Reminder Lists.
enum RemindersWriteTargets {
    /// Resolves a Reminder by UUID, deep link, or unique hex prefix, or by an exact title (scoped to a list).
    static func reminder(
        id: String?,
        title: String?,
        listId: String?,
        completedState: Bool = false,
        in items: [ReminderRecord]
    ) throws -> ReminderRecord {
        if id != nil && title != nil {
            throw RemindersChecks.usage("conflicting_flags", "Pass either a Reminder identifier or --title, not both.")
        }
        if let id {
            return try reminder(id: id, in: items)
        }
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            throw RemindersChecks.usage("target_required", "Pass a Reminder identifier or --title.")
        }
        let matches = items.filter {
            ($0.completed == true) == completedState && $0.title == title && (listId == nil || $0.listId == listId)
        }
        let stateLabel = completedState ? "completed" : "open"
        guard let first = matches.first else {
            throw SmithError(
                code: "reminder_not_found",
                message: "No \(stateLabel) Reminder is titled '\(title)'.",
                exitCode: .notFound
            )
        }
        guard matches.count == 1 else {
            throw SmithError(
                code: "ambiguous_target", message: "\(matches.count) \(stateLabel) Reminders are titled '\(title)'.",
                exitCode: .ambiguousTarget, hint: "Pass one of the candidate identifiers instead.",
                candidates: matches.map(candidate)
            )
        }
        return first
    }

    static func reminder(id: String, in items: [ReminderRecord]) throws -> ReminderRecord {
        let resolved = try RemindersIdentifier.resolveTarget(id, candidates: items.map(candidate))
        guard let match = items.first(where: { RemindersIdentifier.normalizeUUID($0.id) == resolved }) else {
            throw SmithError(code: "reminder_not_found", message: "No Reminder has identifier \(id).",
                              exitCode: .notFound)
        }
        return match
    }

    /// Resolves a list by identifier or case-insensitive title, narrowed by account when given.
    static func list(_ raw: String, account: String?, in lists: [ReminderListRecord]) throws -> ReminderListRecord {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = RemindersIdentifier.normalizeUUID(query)
        let byId = lists.first { $0.id == query || (normalized != nil && $0.id.uppercased() == normalized) }
        if let byId {
            return byId
        }
        let matches = lists.filter {
            $0.title.caseInsensitiveCompare(query) == .orderedSame
                && (account == nil || $0.account?.caseInsensitiveCompare(account ?? "") == .orderedSame)
        }
        guard let first = matches.first else {
            throw SmithError(
                code: "list_not_found", message: "No Reminder List is named '\(query)'.", exitCode: .notFound,
                hint: "Run cobble reminders lists to see list names."
            )
        }
        guard matches.count == 1 else {
            throw SmithError(
                code: "ambiguous_target", message: "\(matches.count) Reminder Lists are named '\(query)'.",
                exitCode: .ambiguousTarget, hint: "Pass --account or a list identifier.",
                candidates: matches.map { SmithCandidate(id: $0.id, title: $0.title, source: $0.account ?? "") }
            )
        }
        return first
    }

    static func candidate(_ item: ReminderRecord) -> SmithCandidate {
        SmithCandidate(id: item.id, title: item.title, source: item.listTitle)
    }
}

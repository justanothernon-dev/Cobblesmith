import Foundation
import GrannyCore

/// Shared Reminder List scope for listing and explicitly targeting a list.
public struct RemindersAccessPolicy: Sendable {
    private let config: GrannyRemindersConfig?

    public init(config: GrannyRemindersConfig?) {
        self.config = config
    }

    var restrictsLists: Bool { config?.lists != nil || config?.excludeLists?.isEmpty == false }

    public func isExcluded(_ list: ReminderListRecord) -> Bool {
        config?.excludeLists?.contains { Self.matches($0, title: list.title, id: list.id) } ?? false
    }

    public func allows(_ list: ReminderListRecord) -> Bool {
        let allowed = config?.lists?.contains { Self.matches($0, title: list.title, id: list.id) } ?? true
        return allowed && !isExcluded(list)
    }

    /// A Recently Deleted item whose source list cannot be named is blocked whenever exclusions are configured,
    /// because a title-based exclusion cannot be ruled out for it.
    public func allowsDeleted(_ item: DeletedReminderRecord) -> Bool {
        let title = item.listTitle ?? ""
        if title.isEmpty, config?.excludeLists?.isEmpty == false { return false }
        return allows(.init(id: item.listId ?? "", title: title, account: item.account))
    }

    public func requireAllowedDeleted(_ item: DeletedReminderRecord) throws {
        guard allowsDeleted(item) else { throw Self.blocked }
    }

    private static var blocked: GrannyError {
        GrannyError(
            code: "reminders_list_blocked", message: "The Reminder List is outside the configured scope.",
            exitCode: .permissionOrGuardBlocked
        )
    }

    public func requireAllowed(_ list: ReminderListRecord) throws {
        guard allows(list) else { throw Self.blocked }
    }

    public func resolve(
        _ target: String, account: String?, in lists: [ReminderListRecord]
    ) throws -> ReminderListRecord {
        let matches = lists.filter {
            Self.matches(target, title: $0.title, id: $0.id)
                && Self.matchesAccount(account, name: $0.account)
        }
        guard let list = matches.first else {
            throw GrannyError(code: "not_found", message: "No matching Reminder List.", exitCode: .notFound)
        }
        guard matches.count == 1 else {
            throw GrannyError(
                code: "ambiguous_target",
                message: "Multiple Reminder Lists match. Supply an account or list UUID.",
                exitCode: .ambiguousTarget, candidates: matches.map { .init(id: $0.id, displayName: $0.title) }
            )
        }
        try requireAllowed(list)
        return list
    }

    static func matches(_ target: String, title: String, id identifier: String) -> Bool {
        let target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if target.caseInsensitiveCompare(title) == .orderedSame { return true }
        guard let uuid = RemindersIdentifier.normalizeUUID(target) else { return false }
        return uuid == RemindersIdentifier.normalizeUUID(identifier)
    }

    static func matchesAccount(_ target: String?, name: String?) -> Bool {
        guard let target else { return true }
        return name?.caseInsensitiveCompare(target.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }
}

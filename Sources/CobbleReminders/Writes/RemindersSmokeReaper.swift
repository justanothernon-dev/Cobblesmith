import Foundation
import SmithCore

/// Summary of disposable `cobble-ci-smoke-*` test containers removed by `RemindersSmokeReaper`.
public struct RemindersSmokeReapReport: Codable, Sendable, Equatable, SmithJSONModel {
    public static let preservedEmptyArrayKeys: Set<String> = [
        "templatesRemoved", "smartListsRemoved", "listsRemoved", "groupsRemoved"
    ]
    public let prefix: String
    public let templatesRemoved: [String]
    public let smartListsRemoved: [String]
    public let listsRemoved: [String]
    public let groupsRemoved: [String]

    public var totalRemoved: Int {
        templatesRemoved.count + smartListsRemoved.count + listsRemoved.count + groupsRemoved.count
    }

    public init(
        prefix: String,
        templatesRemoved: [String] = [],
        smartListsRemoved: [String] = [],
        listsRemoved: [String] = [],
        groupsRemoved: [String] = []
    ) {
        self.prefix = prefix
        self.templatesRemoved = templatesRemoved
        self.smartListsRemoved = smartListsRemoved
        self.listsRemoved = listsRemoved
        self.groupsRemoved = groupsRemoved
    }
}

/// Crash-safe orphan reaper for disposable `cobble-ci-smoke-*` containers left by interrupted smoke runs.
/// Refuses any prefix that does not start with `cobble-ci-smoke-` so real user containers are never touched,
/// and skips containers the configured Reminder List scope excludes.
public enum RemindersSmokeReaper {
    public static let requiredPrefix = "cobble-ci-smoke-"

    public static func reapOrphans(
        prefix: String = requiredPrefix,
        actor: RemindersSerialActor,
        publicStore: any RemindersPublicStore,
        privateStore: any RemindersPrivateStore,
        policy: RemindersAccessPolicy = .init(config: nil)
    ) async throws -> RemindersSmokeReapReport {
        let normalized = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.lowercased().hasPrefix(requiredPrefix) else {
            throw SmithError(
                code: "invalid_smoke_prefix",
                message: "Smoke reaper prefix must start with '\(requiredPrefix)'.",
                exitCode: .usageError
            )
        }
        return try await actor.runSynchronously {
            guard publicStore.authorizationStatus() == .granted else {
                throw SmithError(
                    code: "reminders_permission_required",
                    message: "Reminders full access is required to reap smoke containers.",
                    exitCode: .permissionOrGuardBlocked,
                    missingPermission: "reminders"
                )
            }
            let lists = try publicStore.lists()
            let allowed = policy.restrictsLists ? Set(lists.filter(policy.allows).map(\.id)) : nil
            let scope = Scope(prefix: normalized, policy: policy, allowedListIds: allowed)
            let templatesRemoved = try Self.reapTemplates(scope, store: privateStore)
            let smartListsRemoved = try Self.reapSmartLists(scope, store: privateStore)
            let listsRemoved = try Self.reapLists(scope, lists: lists, store: publicStore)
            let groupsRemoved = try Self.reapGroups(scope, store: privateStore)
            return RemindersSmokeReapReport(
                prefix: normalized,
                templatesRemoved: templatesRemoved,
                smartListsRemoved: smartListsRemoved,
                listsRemoved: listsRemoved,
                groupsRemoved: groupsRemoved
            )
        }
    }

    /// Both the disposable prefix and the configured list scope must permit a deletion.
    private struct Scope {
        let prefix: String
        let policy: RemindersAccessPolicy
        let allowedListIds: Set<String>?

        func reapsContainer(id: String, title: String) -> Bool {
            hasPrefix(title) && policy.allows(.init(id: id, title: title))
        }

        private func hasPrefix(_ title: String) -> Bool {
            title.lowercased().hasPrefix(prefix.lowercased())
        }
    }

    private static func reapTemplates(_ scope: Scope, store: any RemindersPrivateStore) throws -> [String] {
        var removed: [String] = []
        for template in try store.templates() where scope.reapsContainer(id: template.id, title: template.title) {
            try store.deleteTemplate(id: template.id)
            removed.append(template.title)
        }
        return removed
    }

    private static func reapSmartLists(_ scope: Scope, store: any RemindersPrivateStore) throws -> [String] {
        var removed: [String] = []
        for entry in try store.smartLists()
        where entry.record.kind == "custom" && scope.reapsContainer(id: entry.record.id, title: entry.record.title) {
            try store.deleteSmartList(id: entry.record.id)
            removed.append(entry.record.title)
        }
        return removed
    }

    private static func reapLists(_ scope: Scope, lists: [ReminderListRecord],
                                  store: any RemindersPublicStore) throws -> [String] {
        var removed: [String] = []
        for list in lists where scope.reapsContainer(id: list.id, title: list.title) {
            try store.deleteList(id: list.id)
            removed.append(list.title)
        }
        return removed
    }

    private static func reapGroups(_ scope: Scope, store: any RemindersPrivateStore) throws -> [String] {
        var removed: [String] = []
        for group in try store.groups() where scope.reapsContainer(id: group.id, title: group.title) {
            if let allowed = scope.allowedListIds, !allowed.isSuperset(of: group.childListIds) { continue }
            try store.deleteGroup(id: group.id, deleteLists: false)
            removed.append(group.title)
        }
        return removed
    }
}

public extension RemindersWriteService {
    /// Removes orphaned `cobble-ci-smoke-*` disposable containers across templates, smart lists, lists, and groups.
    func reapSmokeOrphans(
        prefix: String = RemindersSmokeReaper.requiredPrefix
    ) async throws -> RemindersSmokeReapReport {
        let writes = publicWrites
        guard let privateStore = writes.privateStore else {
            throw RemindersPhase0.privateWriteUnavailable(["reapSmokeOrphans"])
        }
        return try await RemindersSmokeReaper.reapOrphans(
            prefix: prefix,
            actor: actor,
            publicStore: writes.store,
            privateStore: privateStore,
            policy: writes.policy
        )
    }
}

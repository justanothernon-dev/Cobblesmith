import Foundation
import GrannyCore

/// Summary of disposable `granny-ci-smoke-*` test containers removed by `RemindersSmokeReaper`.
public struct RemindersSmokeReapReport: Codable, Sendable, Equatable {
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

/// Crash-safe orphan reaper for disposable `granny-ci-smoke-*` containers left by interrupted smoke runs.
/// Refuses any prefix that does not start with `granny-ci-smoke-` so real user containers are never touched.
public enum RemindersSmokeReaper {
    public static let requiredPrefix = "granny-ci-smoke-"

    public static func reapOrphans(
        prefix: String = requiredPrefix,
        actor: RemindersSerialActor,
        publicStore: any RemindersPublicStore,
        privateStore: any RemindersPrivateStore
    ) async throws -> RemindersSmokeReapReport {
        let normalized = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.lowercased().hasPrefix(requiredPrefix) else {
            throw GrannyError(
                code: "invalid_smoke_prefix",
                message: "Smoke reaper prefix must start with '\(requiredPrefix)'.",
                exitCode: .usageError
            )
        }
        return try await actor.runSynchronously {
            guard publicStore.authorizationStatus() == .granted else {
                throw GrannyError(
                    code: "reminders_permission_required",
                    message: "Reminders full access is required to reap smoke containers.",
                    exitCode: .permissionOrGuardBlocked,
                    missingPermission: "reminders"
                )
            }
            let templatesRemoved = Self.reapTemplates(prefix: normalized, store: privateStore)
            let smartListsRemoved = Self.reapSmartLists(prefix: normalized, store: privateStore)
            let listsRemoved = Self.reapLists(prefix: normalized, store: publicStore)
            let groupsRemoved = Self.reapGroups(prefix: normalized, store: privateStore)
            return RemindersSmokeReapReport(
                prefix: normalized,
                templatesRemoved: templatesRemoved,
                smartListsRemoved: smartListsRemoved,
                listsRemoved: listsRemoved,
                groupsRemoved: groupsRemoved
            )
        }
    }

    private static func reapTemplates(prefix: String, store: any RemindersPrivateStore) -> [String] {
        var removed: [String] = []
        for template in (try? store.templates()) ?? [] where hasPrefix(template.title, prefix: prefix) {
            if (try? store.deleteTemplate(id: template.id)) != nil {
                removed.append(template.title)
            }
        }
        return removed
    }

    private static func reapSmartLists(prefix: String, store: any RemindersPrivateStore) -> [String] {
        var removed: [String] = []
        for entry in (try? store.smartLists()) ?? []
        where entry.record.kind == "custom" && hasPrefix(entry.record.title, prefix: prefix) {
            if (try? store.deleteSmartList(id: entry.record.id)) != nil {
                removed.append(entry.record.title)
            }
        }
        return removed
    }

    private static func reapLists(prefix: String, store: any RemindersPublicStore) -> [String] {
        var removed: [String] = []
        for list in (try? store.lists()) ?? [] where hasPrefix(list.title, prefix: prefix) {
            if (try? store.deleteList(id: list.id)) != nil {
                removed.append(list.title)
            }
        }
        return removed
    }

    private static func reapGroups(prefix: String, store: any RemindersPrivateStore) -> [String] {
        var removed: [String] = []
        for group in (try? store.groups()) ?? [] where hasPrefix(group.title, prefix: prefix) {
            if (try? store.deleteGroup(id: group.id, deleteLists: false)) != nil {
                removed.append(group.title)
            }
        }
        return removed
    }

    private static func hasPrefix(_ title: String, prefix: String) -> Bool {
        title.lowercased().hasPrefix(prefix.lowercased())
    }
}

public extension RemindersWriteService {
    /// Removes orphaned `granny-ci-smoke-*` disposable containers across templates, smart lists, lists, and groups.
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
            privateStore: privateStore
        )
    }
}

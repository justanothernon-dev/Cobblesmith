import Foundation
import GrannyCore

/// Phase 0 Reminder lookup across both identifier namespaces: the public `EventKit` identifier each item carries
/// and its native `ReminderKit` UUID, which differ on accounts outside iCloud. Runs on the Reminders serial actor.
struct RemindersSplitIdentityIndex {
    let items: [ReminderRecord]
    let privateStore: (any RemindersPrivateStore)?
    private var natives: [String: String]?

    init(items: [ReminderRecord], privateStore: (any RemindersPrivateStore)?) {
        self.items = items
        self.privateStore = privateStore
    }

    /// Resolves a full identifier or a hex prefix. A prefix is matched against both namespaces of every item, so
    /// one that fits two different Reminders is ambiguous even when each match is in a different namespace.
    mutating func reminder(id raw: String) throws -> ReminderRecord {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard RemindersIdentifier.normalizeUUID(query) == nil, let privateStore else {
            return try fullIdentifier(raw)
        }
        let natives = try natives ?? privateStore.nativeIdentifiers(for: items)
        self.natives = natives
        let resolved = try RemindersIdentifier.resolveTarget(
            query, candidates: items.map(RemindersWriteTargets.candidate), nativeIdentifiers: natives
        )
        return try RemindersWriteTargets.reminder(id: resolved, in: items)
    }

    /// A full identifier that is not a public one may be a native UUID, which the private store maps to its alias.
    private func fullIdentifier(_ raw: String) throws -> ReminderRecord {
        do {
            return try RemindersWriteTargets.reminder(id: raw, in: items)
        } catch let error as GrannyError where error.code == "not_found" {
            guard let alias = (try? privateStore?.resolveCanonicalAndAliasIds(raw, listId: nil))?.aliasId else {
                throw error
            }
            return try RemindersWriteTargets.reminder(id: alias, in: items)
        }
    }
}

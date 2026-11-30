import Foundation
import GrannyCore

/// Phase 0 Reminder lookup across both identifier namespaces: the public `EventKit` identifier each item carries
/// and its native `ReminderKit` UUID, which differ on accounts outside iCloud. Runs on the Reminders serial actor.
struct RemindersSplitIdentityIndex {
    let items: [ReminderRecord]
    let privateStore: (any RemindersPrivateStore)?
    private var natives: [String: [String: String]]?

    init(items: [ReminderRecord], privateStore: (any RemindersPrivateStore)?) {
        self.items = items
        self.privateStore = privateStore
    }

    /// Resolves a full identifier or a hex prefix. A prefix is matched against both namespaces of every item, so
    /// one that fits two different Reminders is ambiguous even when each match is in a different namespace.
    mutating func reminder(id raw: String) throws -> ReminderRecord {
        let query = try RemindersIdentifier.Query(raw)
        guard let privateStore else { return try RemindersWriteTargets.reminder(id: raw, in: items) }
        if query.exact != nil {
            do {
                return try RemindersWriteTargets.reminder(id: raw, in: items)
            } catch let error as GrannyError where error.code == "not_found" {
                // A full native UUID may have a different public ID in this list.
            }
        }
        let natives = try natives ?? privateStore.nativeIdentifiers(for: items)
        self.natives = natives
        return try query.resolve(in: items, id: \.id, nativeId: { natives[$0.listId]?[$0.id] },
                                 candidate: RemindersWriteTargets.candidate)
    }
}

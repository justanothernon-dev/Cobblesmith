import Foundation
import GrannyCore

struct ResolvedReminderTarget: Sendable {
    let publicRecord: ReminderRecord
    let nativeId: String

    var nativeRecord: ReminderRecord {
        publicRecord.merging(privateFields: publicRecord, nativeId: nativeId)
    }
}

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

    /// Match both namespaces even for full UUIDs. An exact alias can be another Reminder's native ID.
    mutating func reminder(id raw: String) throws -> ResolvedReminderTarget {
        let query = try RemindersIdentifier.Query(raw)
        let ids = try nativeIdentifiers(matching: query.exact)
        let result = try query.resolve(in: items, id: \.id, nativeId: { ids[$0.listId]?[$0.id] },
                                       candidate: RemindersWriteTargets.candidate)
        return .init(publicRecord: result, nativeId: ids[result.listId]?[result.id] ?? result.id)
    }

    func target(for record: ReminderRecord) throws -> ResolvedReminderTarget {
        let sameID = items.filter {
            $0.listId == record.listId && $0.id.caseInsensitiveCompare(record.id) == .orderedSame
        }
        guard sameID.count == 1 else {
            throw GrannyError(code: "ambiguous_target", message: "Multiple Reminders share this list and identifier.",
                              exitCode: .ambiguousTarget, candidates: sameID.map(RemindersWriteTargets.candidate))
        }
        let ids = try privateStore?.nativeIdentifiers(for: [record], matching: nil)
        let id = ids?[record.listId]?[record.id] ?? record.id
        return .init(publicRecord: record, nativeId: id)
    }

    private mutating func nativeIdentifiers(matching exact: String?) throws -> [String: [String: String]] {
        if let natives { return natives }
        let ids = try privateStore?.nativeIdentifiers(for: items, matching: exact) ?? [:]
        if exact == nil { natives = ids }
        return ids
    }
}

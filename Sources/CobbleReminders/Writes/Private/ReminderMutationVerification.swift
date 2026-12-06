import Foundation
import SmithCore

extension PrivateReminderMutationPlan {
    /// The store verifies merges against its pre-save snapshot. Check the requested postconditions at the seam too.
    func verify(_ row: ReminderRecord) throws {
        var matches = (row.id == reminderId || UUID(uuidString: row.id) != nil) && row.listId == listId
        if let flagged { matches = matches && (row.flagged == true) == flagged }
        if let urgent { matches = matches && (row.urgent == true) == urgent }
        if clearSection || sectionId != nil { matches = matches && row.section?.id == sectionId }
        if promoteToTopLevel { matches = matches && row.parentId == nil }
        if clearAssignment || assignShareeId != nil {
            matches = matches && row.assignment?.assigneeId == assignShareeId
        }
        let handles = Set(messagingPhones + messagingEmails)
        if clearMessagingContact || !handles.isEmpty {
            matches = matches && Set(row.messagingHandles ?? []) == handles
        }
        guard matches && matchesEarlyReminders(row.earlyReminders ?? [])
            && matchesURLs(Set(row.richLinks ?? [])) && matchesTags(Set(row.tags ?? [])) else {
            throw SmithError(code: "verification_mismatch", message: "Readback differs from the requested mutation.")
        }
    }

    private func matchesEarlyReminders(_ actual: [ReminderEarlyAlertRecord]) -> Bool {
        if clearEarlyReminder { return actual.isEmpty }
        if !restoreEarlyReminders.isEmpty { return actual == restoreEarlyReminders }
        if let earlyReminder { return actual.contains { $0.label == earlyReminder } }
        return true
    }

    private func matchesURLs(_ links: Set<String>) -> Bool {
        if clearURLs || replaceURLs != nil { return links == Set((replaceURLs ?? []) + addURLs) }
        return Set(addURLs).isSubset(of: links)
    }

    private func matchesTags(_ rawTags: Set<String>) -> Bool {
        let tags = Set(rawTags.map { $0.lowercased() })
        let added = Set(addTags.map { $0.lowercased() })
        let removed = Set(removeTags.map { $0.lowercased() })
        if clearTags || replaceTags != nil {
            let replaced = Set((replaceTags ?? []).map { $0.lowercased() })
            return tags == replaced.subtracting(removed).union(added)
        }
        return tags.isSuperset(of: added) && tags.isDisjoint(with: removed.subtracting(added))
    }
}

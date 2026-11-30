import Foundation
import GrannyCore

extension PrivateReminderMutationPlan {
    /// The store verifies merges against its pre-save snapshot. Check the requested postconditions at the seam too.
    func verify(_ row: ReminderRecord) throws {
        var matches = row.id == reminderId && row.listId == listId
        if let flagged { matches = matches && row.flagged == flagged }
        if let urgent { matches = matches && row.urgent == urgent }
        if clearSection || sectionId != nil { matches = matches && row.section?.id == sectionId }
        if promoteToTopLevel { matches = matches && row.parentId == nil }
        if let earlyReminder { matches = matches && row.earlyReminders.contains { $0.label == earlyReminder } }
        if clearEarlyReminder { matches = matches && row.earlyReminders.isEmpty }
        if clearAssignment || assignShareeId != nil {
            matches = matches && row.assignment?.assigneeId == assignShareeId
        }
        let handles = Set(messagingPhones + messagingEmails)
        if clearMessagingContact || !handles.isEmpty { matches = matches && Set(row.messagingHandles) == handles }
        if clearURLs || replaceURLs != nil {
            matches = matches && Set(row.richLinks) == Set((replaceURLs ?? []) + addURLs)
        } else {
            matches = matches && Set(addURLs).isSubset(of: Set(row.richLinks))
        }
        guard matches && matchesTags(Set(row.tags)) else {
            throw GrannyError(code: "verification_mismatch", message: "Readback differs from the requested mutation.")
        }
    }

    private func matchesTags(_ tags: Set<String>) -> Bool {
        if clearTags || replaceTags != nil {
            return tags == Set(replaceTags ?? []).subtracting(removeTags).union(addTags)
        }
        return tags.isSuperset(of: addTags) && tags.isDisjoint(with: Set(removeTags).subtracting(addTags))
    }
}

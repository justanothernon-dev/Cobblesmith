import CReminderKit
import Foundation
import GrannyCore

/// Normalized Phase 2 private ReminderKit mutation payload.
public struct PrivateReminderMutationPlan: Sendable, Equatable {
    var images: [ReminderImageInput] = []
    var childDueComponents: [DateComponents?] = []
    public internal(set) var restoreEarlyReminders: [ReminderEarlyAlertRecord] = []
    public internal(set) var reminderId: String
    public internal(set) var listId: String
    public let flagged: Bool?
    public let urgent: Bool?
    public internal(set) var earlyReminder: String?
    public let clearEarlyReminder: Bool
    public internal(set) var sectionId: String?
    public let clearSection: Bool
    public internal(set) var parentId: String?
    public let promoteToTopLevel: Bool
    public internal(set) var subtasks: [ReminderSubtaskDraft]
    public internal(set) var addTags: [String]
    public internal(set) var replaceTags: [String]?
    public internal(set) var removeTags: [String]
    public let clearTags: Bool
    public let addURLs: [String]
    public let replaceURLs: [String]?
    public let clearURLs: Bool
    public let imagePaths: [String]
    public internal(set) var assignShareeId: String?
    public internal(set) var assignOriginatorId: String?
    public let clearAssignment: Bool
    public internal(set) var messagingPhones: [String]
    public internal(set) var messagingEmails: [String]
    public let clearMessagingContact: Bool
    public internal(set) var placement: ReminderPlacementSpec?

    public init(
        reminderId: String,
        listId: String,
        flagged: Bool? = nil,
        urgent: Bool? = nil,
        earlyReminder: String? = nil,
        clearEarlyReminder: Bool = false,
        sectionId: String? = nil,
        clearSection: Bool = false,
        parentId: String? = nil,
        promoteToTopLevel: Bool = false,
        subtasks: [ReminderSubtaskDraft] = [],
        addTags: [String] = [],
        replaceTags: [String]? = nil,
        removeTags: [String] = [],
        clearTags: Bool = false,
        addURLs: [String] = [],
        replaceURLs: [String]? = nil,
        clearURLs: Bool = false,
        imagePaths: [String] = [],
        assignShareeId: String? = nil,
        assignOriginatorId: String? = nil,
        clearAssignment: Bool = false,
        messagingPhones: [String] = [],
        messagingEmails: [String] = [],
        clearMessagingContact: Bool = false,
        placement: ReminderPlacementSpec? = nil
    ) {
        self.reminderId = reminderId
        self.listId = listId
        self.flagged = flagged
        self.urgent = urgent
        self.earlyReminder = earlyReminder
        self.clearEarlyReminder = clearEarlyReminder
        self.sectionId = sectionId
        self.clearSection = clearSection
        self.parentId = parentId
        self.promoteToTopLevel = promoteToTopLevel
        self.subtasks = subtasks
        self.addTags = addTags
        self.replaceTags = replaceTags
        self.removeTags = removeTags
        self.clearTags = clearTags
        self.addURLs = addURLs
        self.replaceURLs = replaceURLs
        self.clearURLs = clearURLs
        self.imagePaths = imagePaths
        self.assignShareeId = assignShareeId
        self.assignOriginatorId = assignOriginatorId
        self.clearAssignment = clearAssignment
        self.messagingPhones = messagingPhones
        self.messagingEmails = messagingEmails
        self.clearMessagingContact = clearMessagingContact
        self.placement = placement
    }
}

/// Private `ReminderKit` store seam confined inside `RemindersSerialActor` with immediate `REMStore` readback.
public protocol RemindersPrivateStore: Sendable {
    func reminderDetails(_ item: ReminderRecord) throws -> ReminderRecord
    func resolveCanonicalAndAliasIds(_ rawId: String, listId: String?) throws -> (nativeId: String, aliasId: String?)?
    /// Maps each item's public identifier to its native `ReminderKit` UUID, leaving out items it cannot find.
    func nativeIdentifiers(for items: [ReminderRecord], matching exact: String?) throws -> [String: [String: String]]
    func listDetails(_ list: ReminderListRecord) throws -> ReminderListRecord
    func preflightCapabilities(_ required: ReminderKitCapabilities) throws
    func applyReminderMutation(_ plan: PrivateReminderMutationPlan) throws -> ReminderRecord
    func reorderReminder(id: String, listId: String, placement: ReminderPlacementSpec) throws -> [String]
    func cloneReminderTree(
        id: String,
        fromListId: String,
        toListId: String
    ) throws -> (newId: String, subtaskMap: [String: String])
    func sharees(listId: String) throws -> [ReminderShareeRecord]

    func sections(listId: String) throws -> [ReminderSectionSummary]
    func createSection(title: String, listId: String) throws -> ReminderSectionSummary
    func renameSection(id: String, listId: String, title: String) throws -> ReminderSectionSummary
    func deleteSection(id: String, listId: String) throws
    func reorderSection(id: String, listId: String, placement: ReminderPlacementSpec) throws -> [ReminderSectionSummary]

    func updateListAppearance(
        id: String,
        title: String?,
        appearance: ReminderListAppearanceInput
    ) throws -> ReminderListRecord
    func setListPinned(id: String, pinned: Bool) throws

    func updateListMetadata(_ list: ReminderListRecord, groupId: String?, clearGroup: Bool,
                            appearance: ReminderListAppearanceInput?) throws -> ReminderListRecord
    func updateGroupMetadata(_ group: ReminderGroupRecord, title: String?,
                             ordered: [String]?) throws -> ReminderGroupRecord
    func groups() throws -> [ReminderGroupRecord]
    func createGroup(title: String, account: String?, listIds: [String]) throws -> ReminderGroupRecord
    func renameGroup(id: String, title: String) throws -> ReminderGroupRecord
    func setListGroup(listId: String, groupId: String?) throws
    func reorderGroupChildLists(groupId: String, orderedListIds: [String]) throws -> ReminderGroupRecord
    func reorderGroup(id: String, account: String?, placement: ReminderPlacementSpec) throws -> [ReminderGroupRecord]
    func deleteGroup(id: String, deleteLists: Bool) throws

    func smartLists() throws -> [(record: ReminderSmartListRecord, rawFilterData: Data?)]
    func createSmartList(
        title: String,
        account: String?,
        filterData: Data,
        appearance: ReminderListAppearanceInput?
    ) throws -> ReminderSmartListRecord
    func updateSmartList(
        id: String,
        title: String?,
        filterData: Data?,
        appearance: ReminderListAppearanceInput?
    ) throws -> ReminderSmartListRecord
    func deleteSmartList(id: String) throws
    func setSmartListPinned(id: String, pinned: Bool) throws

    func templates() throws -> [ReminderTemplateRecord]
    func createTemplate(title: String, fromListId: String) throws -> ReminderTemplateRecord
    func applyTemplate(id: String, newListTitle: String, account: String?) throws -> ReminderListRecord
    func deleteTemplate(id: String) throws

    func deletedReminders() throws -> [DeletedReminderRecord]
    func restoreDeletedReminder(id: String, toListId: String) throws -> ReminderRecord
}

public extension RemindersPrivateStore {
    func deletedReminders() throws -> [DeletedReminderRecord] { [] }
    func updateListMetadata(_ list: ReminderListRecord, groupId: String?, clearGroup: Bool,
                            appearance: ReminderListAppearanceInput?) throws -> ReminderListRecord {
        if groupId != nil || clearGroup { try setListGroup(listId: list.id, groupId: groupId) }
        guard let appearance else { return list }
        return try updateListAppearance(id: list.id, title: nil, appearance: appearance)
    }

    func updateGroupMetadata(_ group: ReminderGroupRecord, title: String?,
                             ordered: [String]?) throws -> ReminderGroupRecord {
        let renamed = try title.map { try renameGroup(id: group.id, title: $0) } ?? group
        guard let ordered else { return renamed }
        return try reorderGroupChildLists(groupId: group.id, orderedListIds: ordered)
    }

    func reminderDetails(_ item: ReminderRecord) throws -> ReminderRecord { item }
    func resolveCanonicalAndAliasIds(_ rawId: String, listId: String?) throws
        -> (nativeId: String, aliasId: String?)? { nil }
    func listDetails(_ list: ReminderListRecord) throws -> ReminderListRecord { list }
    /// A native subject is already resolved. Never adopt another record returned by a later read.
    internal func checkedDetails(_ item: ReminderRecord) throws -> ReminderRecord {
        let details = try reminderDetails(item)
        guard details.id == item.id && details.listId == item.listId else {
            throw GrannyError(code: "verification_mismatch", message: "The native Reminder or its list changed.")
        }
        return details
    }

    func nativeIdentifiers(for items: [ReminderRecord], matching exact: String?) throws -> [String: [String: String]] {
        var natives: [String: [String: String]] = [:]
        for item in items {
            let pair = try resolveCanonicalAndAliasIds(item.id, listId: item.listId)
            natives[item.listId, default: [:]][item.id] = pair?.nativeId
        }
        return natives
    }
}

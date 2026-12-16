import Foundation
import ImageIO
import SmithCore
import UniformTypeIdentifiers

/// Lightweight Reminder identity from a list-scoped candidate fetch; only a matched candidate is hydrated.
public struct ReminderCandidate: Sendable, Equatable {
    public var id: String
    public var listId: String
    public var title: String
    public var completed: Bool
    public var parentId: String?

    public init(id: String, listId: String, title: String, completed: Bool = false, parentId: String? = nil) {
        self.id = id
        self.listId = listId
        self.title = title
        self.completed = completed
        self.parentId = parentId
    }
}

/// Decoded local image attached in the same save as the Reminder's other fields.
public struct ReminderImageInput: Sendable, Equatable {
    public var data: Data
    public var uti: String
    public var width: Int
    public var height: Int

    public init(data: Data, uti: String, width: Int, height: Int) {
        self.data = data
        self.uti = uti
        self.width = width
        self.height = height
    }

    init(path: String) throws {
        guard let bytes = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(source) as String?, UTType(type)?.conforms(to: .image) == true,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else {
            throw RemindersChecks.usage("invalid_image", "Expected a readable local image file.")
        }
        self.init(data: bytes, uti: type, width: width, height: height)
    }
}

/// One spec-driven Reminder mutation committed in a single `ReminderKit` save.
/// A nil `reminderId` creates a Reminder in `listId`; otherwise it updates, completes, moves, or reparents it.
public struct ReminderMutationSpec: Sendable, Equatable {
    public var reminderId: String?
    public var listId: String
    public var reparentToListId: String?
    public var title: String?
    public var notes: String?
    public var clearNotes = false
    public var due: ParsedReminderDate?
    public var clearDue = false
    public var start: ParsedReminderDate?
    public var clearStart = false
    public var priority: String?
    public var completed: Bool?
    public var replaceDateAlarms: [ReminderAlarmRecord]?
    public var replaceLocationAlarm: ReminderAlarmRecord?
    public var clearAlarms = false
    public var clearLocation = false
    public var recurrence: ReminderRecurrenceRecord?
    public var clearRecurrence = false
    public var flagged: Bool?
    public var urgent: Bool?
    public var earlyReminder: String?
    public var clearEarlyReminder = false
    public var sectionId: String?
    public var clearSection = false
    public var parentId: String?
    public var promoteToTopLevel = false
    public var subtasks: [ReminderSubtaskDraft] = []
    public var childDueComponents: [DateComponents?] = []
    public var addTags: [String] = []
    public var replaceTags: [String]?
    public var removeTags: [String] = []
    public var clearTags = false
    public var addURLs: [String] = []
    public var replaceURLs: [String]?
    public var clearURLs = false
    public var images: [ReminderImageInput] = []
    public var assignShareeId: String?
    public var assignOriginatorId: String?
    public var clearAssignment = false
    public var messagingPhones: [String] = []
    public var messagingEmails: [String] = []
    public var clearMessagingContact = false
    public var placement: ReminderPlacementSpec?

    public init(reminderId: String? = nil, listId: String) {
        self.reminderId = reminderId
        self.listId = listId
    }
}

/// Single Reminders write store seam confined inside `RemindersSerialActor`.
/// `ReminderListRecord` carries an internal, never-encoded `supportsMoveAcrossSharedLists` (from `CRKListDTO`, or set
/// on fakes) so the pre-save shared-list move guard can inspect it.
public protocol RemindersStore: Sendable {
    func lists() throws -> [ReminderListRecord]
    func list(id: String) throws -> ReminderListRecord?
    func defaultList() throws -> ReminderListRecord
    func reminderCount(inListId: String) throws -> Int
    func reminder(id: String, listId: String?) throws -> ReminderRecord?
    func reminderCandidates(inListId: String, includeCompleted: Bool) throws -> [ReminderCandidate]
    func applyReminderMutation(_ spec: ReminderMutationSpec) throws -> ReminderRecord
    func deleteReminder(id: String, listId: String) throws
    func reorderReminder(id: String, listId: String, placement: ReminderPlacementSpec) throws -> [String]
    func sharees(listId: String) throws -> [ReminderShareeRecord]

    func createList(
        title: String, account: String?, groupId: String?, appearance: ReminderListAppearanceInput?
    ) throws -> ReminderListRecord
    func updateListMetadata(
        id: String, title: String?, groupId: String?, clearGroup: Bool, appearance: ReminderListAppearanceInput?
    ) throws -> ReminderListRecord
    func setListPinned(id: String, pinned: Bool) throws
    func deleteList(id: String) throws

    func sections(listId: String) throws -> [ReminderSectionSummary]
    func createSection(title: String, listId: String) throws -> ReminderSectionSummary
    func renameSection(id: String, listId: String, title: String) throws -> ReminderSectionSummary
    func deleteSection(id: String, listId: String) throws
    /// Open and completed Reminders (and Subtasks) that belong to a Section.
    func reminderCount(inSectionId: String, listId: String) throws -> Int
    func reorderSection(id: String, listId: String, placement: ReminderPlacementSpec) throws -> [ReminderSectionSummary]

    func groups() throws -> [ReminderGroupRecord]
    func createGroup(title: String, account: String?, listIds: [String]) throws -> ReminderGroupRecord
    func updateGroupMetadata(id: String, title: String?, orderedListIds: [String]?) throws -> ReminderGroupRecord
    func reorderGroup(id: String, account: String?, placement: ReminderPlacementSpec) throws -> [ReminderGroupRecord]
    func deleteGroup(id: String, deleteLists: Bool) throws

    func smartLists() throws -> [(record: ReminderSmartListRecord, rawFilterData: Data?)]
    func createSmartList(
        title: String, account: String?, filterData: Data, appearance: ReminderListAppearanceInput?
    ) throws -> ReminderSmartListRecord
    func updateSmartList(
        id: String, title: String?, filterData: Data?, appearance: ReminderListAppearanceInput?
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

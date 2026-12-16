import Foundation
import SmithCore

/// Canonical Reminder record returned by `list` (compact) and `get` (full).
public struct ReminderRecord: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let listId: String
    public let listTitle: String
    public let account: String?
    public let section: ReminderSectionSummary?
    public let parentId: String?
    public let parentTitle: String?
    public let completed: Bool?
    public let completionDate: String?
    public let dueDate: String?
    public let startDate: String?
    public let creationDate: String?
    public let allDay: Bool?
    public let priority: String?
    public let flagged: Bool?
    public let urgent: Bool?
    public let notes: String?
    public let notesTruncated: Bool?
    public let url: String?
    public let richLinks: [String]?
    public let tags: [String]?
    public let subtasks: [ReminderSubtaskSummary]?
    public let openSubtaskCount: Int?
    public let earlyReminders: [ReminderEarlyAlertRecord]?
    public let alarms: [ReminderAlarmRecord]?
    public let recurrence: ReminderRecurrenceRecord?
    public let messagingHandles: [String]?
    public let assignment: ReminderAssignmentRecord?
    public let attachments: [ReminderAttachmentRecord]?

    public init(
        id: String,
        title: String,
        listId: String,
        listTitle: String,
        account: String? = nil,
        section: ReminderSectionSummary? = nil,
        parentId: String? = nil,
        parentTitle: String? = nil,
        completed: Bool = false,
        completionDate: String? = nil,
        dueDate: String? = nil,
        startDate: String? = nil,
        creationDate: String? = nil,
        allDay: Bool = false,
        priority: String? = nil,
        flagged: Bool = false,
        urgent: Bool = false,
        notes: String? = nil,
        notesTruncated: Bool = false,
        url: String? = nil,
        richLinks: [String] = [],
        tags: [String] = [],
        subtasks: [ReminderSubtaskSummary] = [],
        openSubtaskCount: Int = 0,
        earlyReminders: [ReminderEarlyAlertRecord] = [],
        alarms: [ReminderAlarmRecord] = [],
        recurrence: ReminderRecurrenceRecord? = nil,
        messagingHandles: [String] = [],
        assignment: ReminderAssignmentRecord? = nil,
        attachments: [ReminderAttachmentRecord] = []
    ) {
        self.id = id
        self.title = title
        self.listId = listId
        self.listTitle = listTitle
        self.account = account
        self.section = section
        self.parentId = parentId
        self.parentTitle = parentTitle
        self.completed = completed ? true : nil
        self.completionDate = completionDate
        self.dueDate = dueDate
        self.startDate = startDate
        self.creationDate = creationDate
        self.allDay = allDay ? true : nil
        self.priority = priority == "none" ? nil : priority
        self.flagged = flagged ? true : nil
        self.urgent = urgent ? true : nil
        self.notes = notes
        self.notesTruncated = notesTruncated ? true : nil
        self.url = url
        self.richLinks = richLinks.isEmpty ? nil : richLinks
        self.tags = tags.isEmpty ? nil : tags
        self.subtasks = subtasks.isEmpty ? nil : subtasks
        self.openSubtaskCount = openSubtaskCount > 0 ? openSubtaskCount : nil
        self.earlyReminders = earlyReminders.isEmpty ? nil : earlyReminders
        self.alarms = alarms.isEmpty ? nil : alarms
        self.recurrence = recurrence
        self.messagingHandles = messagingHandles.isEmpty ? nil : messagingHandles
        self.assignment = assignment
        self.attachments = attachments.isEmpty ? nil : attachments
    }
}

/// Reminder List container returned as a `list` row by `cobble reminders sidebar`, with its ordered Sections.
public struct ReminderListRecord: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let account: String?
    public let accountId: String?
    public let groupId: String?
    public let groupTitle: String?
    public let color: String?
    public let emblem: String?
    public let pinned: Bool?
    public let shared: Bool?
    public let openCount: Int
    public let completedCount: Int
    public let sections: [ReminderSectionSummary]?
    /// Whether the owning account lets Reminders move across shared lists; checked before a move, never encoded.
    var supportsMoveAcrossSharedLists = true

    private enum CodingKeys: String, CodingKey {
        case id, title, account, accountId, groupId, groupTitle, color, emblem, pinned, shared, openCount
        case completedCount, sections
    }

    public init(
        id: String,
        title: String,
        account: String? = nil,
        accountId: String? = nil,
        groupId: String? = nil,
        groupTitle: String? = nil,
        color: String? = nil,
        emblem: String? = nil,
        pinned: Bool = false,
        shared: Bool = false,
        openCount: Int = 0,
        completedCount: Int = 0,
        sections: [ReminderSectionSummary] = [],
        supportsMoveAcrossSharedLists: Bool = true
    ) {
        self.id = id
        self.title = title
        self.account = account
        self.accountId = accountId
        self.groupId = groupId
        self.groupTitle = groupTitle
        self.color = color
        self.emblem = emblem
        self.pinned = pinned ? true : nil
        self.shared = shared ? true : nil
        self.openCount = openCount
        self.completedCount = completedCount
        self.sections = sections.isEmpty ? nil : sections
        self.supportsMoveAcrossSharedLists = supportsMoveAcrossSharedLists
    }
}

/// List Group returned as a `group` row by `cobble reminders sidebar`.
public struct ReminderGroupRecord: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let account: String?
    public let accountId: String?
    public let childListIds: [String]?
    public let childListTitles: [String]?
    public let openCount: Int

    public init(
        id: String,
        title: String,
        account: String? = nil,
        accountId: String? = nil,
        childListIds: [String] = [],
        childListTitles: [String] = [],
        openCount: Int = 0
    ) {
        self.id = id
        self.title = title
        self.account = account
        self.accountId = accountId
        self.childListIds = childListIds.isEmpty ? nil : childListIds
        self.childListTitles = childListTitles.isEmpty ? nil : childListTitles
        self.openCount = openCount
    }
}

/// Tag count summary returned by `cobble reminders tags`.
public struct ReminderTagRecord: Codable, Sendable, Equatable {
    public let name: String
    public let openCount: Int
    public let totalCount: Int

    public init(name: String, openCount: Int, totalCount: Int = 0) {
        self.name = name
        self.openCount = openCount
        self.totalCount = totalCount
    }
}

/// Built-in or custom Smart List returned as a `smartList` row by `cobble reminders sidebar`.
public struct ReminderSmartListRecord: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let kind: String
    public let smartListType: String
    public let account: String?
    public let color: String?
    public let emblem: String?
    public let pinned: Bool?
    public let filterEncoding: String?
    public let filterSummary: String?

    public init(
        id: String,
        title: String,
        kind: String,
        smartListType: String,
        account: String? = nil,
        color: String? = nil,
        emblem: String? = nil,
        pinned: Bool = false,
        filterEncoding: String? = nil,
        filterSummary: String? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.smartListType = smartListType
        self.account = account
        self.color = color
        self.emblem = emblem
        self.pinned = pinned ? true : nil
        self.filterEncoding = filterEncoding
        self.filterSummary = filterSummary
    }
}

/// Reusable Template returned as a `template` row by `cobble reminders sidebar`.
public struct ReminderTemplateRecord: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let account: String?
    public let color: String?
    public let emblem: String?
    public let sectionCount: Int
    public let itemCount: Int
    public let sections: [ReminderSectionSummary]?
    public let itemTitles: [String]?

    public init(
        id: String,
        title: String,
        account: String? = nil,
        color: String? = nil,
        emblem: String? = nil,
        sectionCount: Int = 0,
        itemCount: Int = 0,
        sections: [ReminderSectionSummary] = [],
        itemTitles: [String] = []
    ) {
        self.id = id
        self.title = title
        self.account = account
        self.color = color
        self.emblem = emblem
        self.sectionCount = sectionCount
        self.itemCount = itemCount
        self.sections = sections.isEmpty ? nil : sections
        self.itemTitles = itemTitles.isEmpty ? nil : itemTitles
    }
}

/// Recoverable item in Recently Deleted returned by `cobble reminders deleted`.
public struct DeletedReminderRecord: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let listId: String?
    public let listTitle: String?
    public let account: String?
    public let parentId: String?
    public let subtaskCount: Int
    public let deletionDate: String?

    public init(
        id: String,
        title: String,
        listId: String? = nil,
        listTitle: String? = nil,
        account: String? = nil,
        parentId: String? = nil,
        subtaskCount: Int = 0,
        deletionDate: String? = nil
    ) {
        self.id = id
        self.title = title
        self.listId = listId
        self.listTitle = listTitle
        self.account = account
        self.parentId = parentId
        self.subtaskCount = subtaskCount
        self.deletionDate = deletionDate
    }
}

/// The sidebar container kinds `cobble reminders sidebar --kind` selects.
public enum ReminderSidebarKind: String, Sendable, Equatable, CaseIterable {
    case lists, groups
    case smartLists = "smart-lists"
    case templates
}

/// One `cobble reminders sidebar` row, encoded as a single-key object naming its kind, such as `{"list":{...}}`.
public enum ReminderSidebarRow: Codable, Sendable, Equatable {
    case list(ReminderListRecord)
    case group(ReminderGroupRecord)
    case smartList(ReminderSmartListRecord)
    case template(ReminderTemplateRecord)

    private enum CodingKeys: String, CodingKey { case list, group, smartList, template }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        if let row = try box.decodeIfPresent(ReminderListRecord.self, forKey: .list) {
            self = .list(row)
        } else if let row = try box.decodeIfPresent(ReminderGroupRecord.self, forKey: .group) {
            self = .group(row)
        } else if let row = try box.decodeIfPresent(ReminderSmartListRecord.self, forKey: .smartList) {
            self = .smartList(row)
        } else {
            self = .template(try box.decode(ReminderTemplateRecord.self, forKey: .template))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .list(row): try box.encode(row, forKey: .list)
        case let .group(row): try box.encode(row, forKey: .group)
        case let .smartList(row): try box.encode(row, forKey: .smartList)
        case let .template(row): try box.encode(row, forKey: .template)
        }
    }
}

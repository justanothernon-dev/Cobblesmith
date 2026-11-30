import Foundation
import GrannyCore

/// Canonical Reminder record returned across window, list, search, get, and export views.
public struct ReminderRecord: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let listId: String
    public let listTitle: String
    public let account: String?
    public let section: ReminderSectionSummary?
    public let parentId: String?
    public let parentTitle: String?
    public let completed: Bool
    public let completionDate: String?
    public let dueDate: String?
    public let startDate: String?
    public let allDay: Bool
    public let priority: String?
    public let flagged: Bool
    public let urgent: Bool
    public let notes: String?
    public let notesTruncated: Bool
    public let url: String?
    public let richLinks: [String]
    public let tags: [String]
    public let subtasks: [ReminderSubtaskSummary]
    public let openSubtaskCount: Int
    public let earlyReminders: [ReminderEarlyAlertRecord]
    public let alarms: [ReminderAlarmRecord]
    public let recurrence: ReminderRecurrenceRecord?
    public let messagingHandles: [String]
    public let assignment: ReminderAssignmentRecord?
    public let attachments: [ReminderAttachmentRecord]
    public let deepLink: String?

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
        attachments: [ReminderAttachmentRecord] = [],
        deepLink: String? = nil
    ) {
        self.id = id
        self.title = title
        self.listId = listId
        self.listTitle = listTitle
        self.account = account
        self.section = section
        self.parentId = parentId
        self.parentTitle = parentTitle
        self.completed = completed
        self.completionDate = completionDate
        self.dueDate = dueDate
        self.startDate = startDate
        self.allDay = allDay
        self.priority = priority
        self.flagged = flagged
        self.urgent = urgent
        self.notes = notes
        self.notesTruncated = notesTruncated
        self.url = url
        self.richLinks = richLinks
        self.tags = tags
        self.subtasks = subtasks
        self.openSubtaskCount = openSubtaskCount
        self.earlyReminders = earlyReminders
        self.alarms = alarms
        self.recurrence = recurrence
        self.messagingHandles = messagingHandles
        self.assignment = assignment
        self.attachments = attachments
        self.deepLink = deepLink
    }
}

/// Reminder List container summary returned by `granny reminders lists`.
public struct ReminderListRecord: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let account: String?
    public let accountId: String?
    public let groupId: String?
    public let groupTitle: String?
    public let color: String?
    public let emblem: String?
    public let pinned: Bool
    public let shared: Bool
    public let openCount: Int
    public let completedCount: Int
    public let sections: [ReminderSectionSummary]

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
        sections: [ReminderSectionSummary] = []
    ) {
        self.id = id
        self.title = title
        self.account = account
        self.accountId = accountId
        self.groupId = groupId
        self.groupTitle = groupTitle
        self.color = color
        self.emblem = emblem
        self.pinned = pinned
        self.shared = shared
        self.openCount = openCount
        self.completedCount = completedCount
        self.sections = sections
    }
}

/// List Group sidebar container returned by `granny reminders groups`.
public struct ReminderGroupRecord: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let account: String?
    public let accountId: String?
    public let childListIds: [String]
    public let childListTitles: [String]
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
        self.childListIds = childListIds
        self.childListTitles = childListTitles
        self.openCount = openCount
    }
}

/// Tag count summary returned by `granny reminders tags`.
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

/// Built-in or custom Smart List returned by `granny reminders smart-lists`.
public struct ReminderSmartListRecord: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let kind: String
    public let smartListType: String
    public let account: String?
    public let color: String?
    public let emblem: String?
    public let pinned: Bool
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
        self.pinned = pinned
        self.filterEncoding = filterEncoding
        self.filterSummary = filterSummary
    }
}

/// Reusable Template summary returned by `granny reminders templates`.
public struct ReminderTemplateRecord: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let account: String?
    public let color: String?
    public let emblem: String?
    public let sectionCount: Int
    public let itemCount: Int
    public let sections: [ReminderSectionSummary]
    public let itemTitles: [String]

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
        self.sections = sections
        self.itemTitles = itemTitles
    }
}

/// Recoverable item in Recently Deleted returned by `granny reminders deleted`.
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

/// Export payload returned by `granny reminders export`.
public struct RemindersExportOutput: Sendable, Equatable {
    public let format: String
    public let meta: RemindersMeta
    public let records: [ReminderRecord]
    public let csvText: String?

    public init(format: String, meta: RemindersMeta, records: [ReminderRecord], csvText: String? = nil) {
        self.format = format
        self.meta = meta
        self.records = records
        self.csvText = csvText
    }
}

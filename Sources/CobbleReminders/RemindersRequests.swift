import Foundation
import SmithCore

/// Shared filtering, pagination, and inline expansion options across Reminder read commands.
public struct RemindersReadOptions: Sendable, Equatable {
    public let list: String?
    public let account: String?
    public let allLists: Bool
    public let section: String?
    public let tag: String?
    public let flaggedOnly: Bool
    public let includeCompleted: Bool
    public let includeNotes: Bool
    public let fullNotes: Bool
    public let includeSubtasks: Bool
    public let beforeTodayOnly: Bool
    public let limit: Int?
    public let cursor: String?
    public let all: Bool
    public let view: OutputView

    public init(
        list: String? = nil,
        account: String? = nil,
        allLists: Bool = false,
        section: String? = nil,
        tag: String? = nil,
        flaggedOnly: Bool = false,
        includeCompleted: Bool = false,
        includeNotes: Bool = true,
        fullNotes: Bool = false,
        includeSubtasks: Bool = true,
        beforeTodayOnly: Bool = false,
        limit: Int? = nil,
        cursor: String? = nil,
        all: Bool = false,
        view: OutputView = .summary
    ) {
        self.list = list
        self.account = account
        self.allLists = allLists
        self.section = section
        self.tag = tag
        self.flaggedOnly = flaggedOnly
        self.includeCompleted = includeCompleted
        self.includeNotes = includeNotes
        self.fullNotes = fullNotes
        self.includeSubtasks = includeSubtasks
        self.beforeTodayOnly = beforeTodayOnly
        self.limit = limit
        self.cursor = cursor
        self.all = all
        self.view = view
    }
}

/// Child Subtask draft accepted during `create` or `update`.
public struct ReminderSubtaskDraft: Codable, Sendable, Equatable {
    public let title: String
    public let notes: String?
    public let due: String?
    public let priority: String?
    public let flagged: Bool?
    public let tags: [String]

    public init(
        title: String,
        notes: String? = nil,
        due: String? = nil,
        priority: String? = nil,
        flagged: Bool? = nil,
        tags: [String] = []
    ) {
        self.title = title
        self.notes = notes
        self.due = due
        self.priority = priority
        self.flagged = flagged
        self.tags = tags
    }
}

/// Location geofence input validated in Phase 0 before store mutations.
public struct ReminderLocationInput: Codable, Sendable, Equatable {
    public let title: String?
    public let address: String?
    public let latitude: Double?
    public let longitude: Double?
    public let radiusMeters: Double?
    public let proximity: String?

    public init(
        title: String? = nil,
        address: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        radiusMeters: Double? = nil,
        proximity: String? = nil
    ) {
        self.title = title
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = radiusMeters
        self.proximity = proximity
    }
}

/// Relative or absolute placement options for manual Reminder, Section, or List Group ordering.
public struct ReminderPlacementSpec: Codable, Sendable, Equatable {
    public let first: Bool
    public let last: Bool
    public let beforeId: String?
    public let afterId: String?

    public init(first: Bool = false, last: Bool = false, beforeId: String? = nil, afterId: String? = nil) {
        self.first = first
        self.last = last
        self.beforeId = beforeId
        self.afterId = afterId
    }

    public var isSpecified: Bool {
        first || last || beforeId != nil || afterId != nil
    }
}

/// Request payload for `cobble reminders create`.
public struct ReminderCreateRequest: Sendable, Equatable {
    public let title: String
    public let list: String?
    public let account: String?
    public let section: String?
    public let parentId: String?
    public let notes: String?
    public let due: String?
    public let start: String?
    public let priority: String?
    public let flagged: Bool?
    public let urgent: Bool?
    public let earlyReminder: String?
    public let alarms: [String]
    public let recurrence: String?
    public let recurrenceUntil: String?
    public let recurrenceCount: Int?
    public let location: ReminderLocationInput?
    public let urls: [String]
    public let tags: [String]
    public let subtasks: [ReminderSubtaskDraft]
    public let imagePaths: [String]
    public let assign: String?
    public let messagingContact: String?
    public let placement: ReminderPlacementSpec?
    public let dryRun: Bool

    public init(
        title: String,
        list: String? = nil,
        account: String? = nil,
        section: String? = nil,
        parentId: String? = nil,
        notes: String? = nil,
        due: String? = nil,
        start: String? = nil,
        priority: String? = nil,
        flagged: Bool? = nil,
        urgent: Bool? = nil,
        earlyReminder: String? = nil,
        alarms: [String] = [],
        recurrence: String? = nil,
        recurrenceUntil: String? = nil,
        recurrenceCount: Int? = nil,
        location: ReminderLocationInput? = nil,
        urls: [String] = [],
        tags: [String] = [],
        subtasks: [ReminderSubtaskDraft] = [],
        imagePaths: [String] = [],
        assign: String? = nil,
        messagingContact: String? = nil,
        placement: ReminderPlacementSpec? = nil,
        dryRun: Bool = false
    ) {
        self.title = title
        self.list = list
        self.account = account
        self.section = section
        self.parentId = parentId
        self.notes = notes
        self.due = due
        self.start = start
        self.priority = priority
        self.flagged = flagged
        self.urgent = urgent
        self.earlyReminder = earlyReminder
        self.alarms = alarms
        self.recurrence = recurrence
        self.recurrenceUntil = recurrenceUntil
        self.recurrenceCount = recurrenceCount
        self.location = location
        self.urls = urls
        self.tags = tags
        self.subtasks = subtasks
        self.imagePaths = imagePaths
        self.assign = assign
        self.messagingContact = messagingContact
        self.placement = placement
        self.dryRun = dryRun
    }
}

/// Request payload for `cobble reminders update`.
public struct ReminderUpdateRequest: Sendable, Equatable {
    public let targetId: String?
    public let matchTitle: String?
    public let list: String?
    public let account: String?
    public let newTitle: String?
    public let notes: String?
    public let clearNotes: Bool
    public let due: String?
    public let clearDue: Bool
    public let start: String?
    public let clearStart: Bool
    public let priority: String?
    public let flagged: Bool?
    public let urgent: Bool?
    public let earlyReminder: String?
    public let alarms: [String]
    public let clearAlarms: Bool
    public let recurrence: String?
    public let recurrenceUntil: String?
    public let recurrenceCount: Int?
    public let clearRecurrence: Bool
    public let location: ReminderLocationInput?
    public let clearLocation: Bool
    public let section: String?
    public let clearSection: Bool
    public let parentId: String?
    public let promoteToTopLevel: Bool
    public let addURLs: [String]
    public let replaceURLs: [String]?
    public let clearURLs: Bool
    public let addTags: [String]
    public let replaceTags: [String]?
    public let removeTags: [String]
    public let clearTags: Bool
    public let subtasks: [ReminderSubtaskDraft]
    public let imagePaths: [String]
    public let assign: String?
    public let unassign: Bool
    public let messagingContact: String?
    public let clearMessagingContact: Bool
    public let dryRun: Bool

    public init(
        targetId: String? = nil,
        matchTitle: String? = nil,
        list: String? = nil,
        account: String? = nil,
        newTitle: String? = nil,
        notes: String? = nil,
        clearNotes: Bool = false,
        due: String? = nil,
        clearDue: Bool = false,
        start: String? = nil,
        clearStart: Bool = false,
        priority: String? = nil,
        flagged: Bool? = nil,
        urgent: Bool? = nil,
        earlyReminder: String? = nil,
        alarms: [String] = [],
        clearAlarms: Bool = false,
        recurrence: String? = nil,
        recurrenceUntil: String? = nil,
        recurrenceCount: Int? = nil,
        clearRecurrence: Bool = false,
        location: ReminderLocationInput? = nil,
        clearLocation: Bool = false,
        section: String? = nil,
        clearSection: Bool = false,
        parentId: String? = nil,
        promoteToTopLevel: Bool = false,
        addURLs: [String] = [],
        replaceURLs: [String]? = nil,
        clearURLs: Bool = false,
        addTags: [String] = [],
        replaceTags: [String]? = nil,
        removeTags: [String] = [],
        clearTags: Bool = false,
        subtasks: [ReminderSubtaskDraft] = [],
        imagePaths: [String] = [],
        assign: String? = nil,
        unassign: Bool = false,
        messagingContact: String? = nil,
        clearMessagingContact: Bool = false,
        dryRun: Bool = false
    ) {
        self.targetId = targetId
        self.matchTitle = matchTitle
        self.list = list
        self.account = account
        self.newTitle = newTitle
        self.notes = notes
        self.clearNotes = clearNotes
        self.due = due
        self.clearDue = clearDue
        self.start = start
        self.clearStart = clearStart
        self.priority = priority
        self.flagged = flagged
        self.urgent = urgent
        self.earlyReminder = earlyReminder
        self.alarms = alarms
        self.clearAlarms = clearAlarms
        self.recurrence = recurrence
        self.recurrenceUntil = recurrenceUntil
        self.recurrenceCount = recurrenceCount
        self.clearRecurrence = clearRecurrence
        self.location = location
        self.clearLocation = clearLocation
        self.section = section
        self.clearSection = clearSection
        self.parentId = parentId
        self.promoteToTopLevel = promoteToTopLevel
        self.addURLs = addURLs
        self.replaceURLs = replaceURLs
        self.clearURLs = clearURLs
        self.addTags = addTags
        self.replaceTags = replaceTags
        self.removeTags = removeTags
        self.clearTags = clearTags
        self.subtasks = subtasks
        self.imagePaths = imagePaths
        self.assign = assign
        self.unassign = unassign
        self.messagingContact = messagingContact
        self.clearMessagingContact = clearMessagingContact
        self.dryRun = dryRun
    }
}

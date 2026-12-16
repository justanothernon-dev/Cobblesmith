import Foundation
import SmithCore

/// Appearance specification for Reminder Lists and Custom Smart Lists.
public struct ReminderListAppearanceInput: Codable, Sendable, Equatable {
    public let color: String?
    public let emblem: String?
    public let emoji: String?

    public init(color: String? = nil, emblem: String? = nil, emoji: String? = nil) {
        self.color = color
        self.emblem = emblem
        self.emoji = emoji
    }
}

/// Validated filter specification for Custom Smart Lists (`REMSmartList.filterData`).
public struct ReminderSmartListFilterInput: Codable, Sendable, Equatable {
    public let match: String
    public let tags: [String]
    public let datePreset: String?
    public let dateFrom: String?
    public let dateTo: String?
    public let timeOfDay: String?
    public let priority: String?
    public let flagged: Bool?
    public internal(set) var location: ReminderLocationInput?
    public let vehicle: String?
    public internal(set) var includeLists: [String]
    public internal(set) var excludeLists: [String]

    public init(
        match: String = "all",
        tags: [String] = [],
        datePreset: String? = nil,
        dateFrom: String? = nil,
        dateTo: String? = nil,
        timeOfDay: String? = nil,
        priority: String? = nil,
        flagged: Bool? = nil,
        location: ReminderLocationInput? = nil,
        vehicle: String? = nil,
        includeLists: [String] = [],
        excludeLists: [String] = []
    ) {
        self.match = match
        self.tags = tags
        self.datePreset = datePreset
        self.dateFrom = dateFrom
        self.dateTo = dateTo
        self.timeOfDay = timeOfDay
        self.priority = priority
        self.flagged = flagged
        self.location = location
        self.vehicle = vehicle
        self.includeLists = includeLists
        self.excludeLists = excludeLists
    }
}

/// Field diff entry inside a `ReminderWriteReceipt`.
public struct ReminderFieldChange: Codable, Sendable, Equatable {
    public let field: String
    public let before: String?
    public let after: String?

    public init(field: String, before: String? = nil, after: String? = nil) {
        self.field = field
        self.before = before
        self.after = after
    }
}

/// Inline error detail carried on failed or uncertain per-item batch receipts.
public struct ReminderInlineError: Codable, Sendable, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

/// Structured Write Receipt returned for Reminder, List, Group, Section, Smart List, and Template mutations.
public struct ReminderWriteReceipt: Codable, Sendable, Equatable {
    public let action: String
    public let status: String
    public let id: String?
    public let title: String?
    public let listId: String?
    public let listTitle: String?
    public let account: String?
    public let deleted: Bool?
    public let retrySafe: Bool?
    public let orderedIds: [String]?
    public let due: String?
    public let dueWeekday: String?
    public let start: String?
    public let startWeekday: String?
    // Only an uncertain write needs to distinguish an explicitly empty set of committed fields.
    private let encodedCommittedFields: [String]?
    public var committedFields: [String] { encodedCommittedFields ?? [] }
    public let failedFields: [String]?
    public let changes: [ReminderFieldChange]?
    /// A completed repeating Reminder stayed open with the same ID at its next occurrence.
    public let recurringAdvanced: Bool?
    public let previousDueDate: String?
    public let nextDueDate: String?
    public let reminder: ReminderRecord?
    public let warning: String?
    public let hint: String?
    public let nextCommand: String?
    public let error: ReminderInlineError?

    private enum CodingKeys: String, CodingKey {
        case action, status, id, title, listId, listTitle, account, deleted, retrySafe, orderedIds
        case due, dueWeekday, start, startWeekday, failedFields, changes, recurringAdvanced, previousDueDate
        case nextDueDate, reminder, warning, hint, nextCommand, error
        case encodedCommittedFields = "committedFields"
    }

    public init(
        action: String,
        status: String = "verified",
        id: String? = nil,
        title: String? = nil,
        listId: String? = nil,
        listTitle: String? = nil,
        account: String? = nil,
        deleted: Bool? = nil,
        retrySafe: Bool? = nil,
        orderedIds: [String]? = nil,
        due: String? = nil,
        dueWeekday: String? = nil,
        start: String? = nil,
        startWeekday: String? = nil,
        committedFields: [String] = [],
        failedFields: [String] = [],
        changes: [ReminderFieldChange] = [],
        recurringAdvanced: Bool = false,
        previousDueDate: String? = nil,
        nextDueDate: String? = nil,
        reminder: ReminderRecord? = nil,
        warning: String? = nil,
        hint: String? = nil,
        nextCommand: String? = nil,
        error: ReminderInlineError? = nil
    ) {
        self.action = action
        self.status = status
        self.id = id
        self.title = title
        self.listId = listId
        self.listTitle = listTitle
        self.account = account
        self.deleted = deleted
        self.retrySafe = retrySafe
        self.orderedIds = orderedIds
        self.due = due
        self.dueWeekday = dueWeekday
        self.start = start
        self.startWeekday = startWeekday
        encodedCommittedFields = status == "uncertain" || !committedFields.isEmpty ? committedFields : nil
        self.failedFields = failedFields.isEmpty ? nil : failedFields
        self.changes = changes.isEmpty ? nil : changes
        self.recurringAdvanced = recurringAdvanced ? true : nil
        self.previousDueDate = previousDueDate
        self.nextDueDate = nextDueDate
        self.reminder = reminder
        self.warning = warning
        self.hint = hint
        self.nextCommand = nextCommand
        self.error = error
    }
}

/// Typed write page returned by `RemindersWriteService`.
public typealias RemindersWritePage = SmithPage<EmptyOutcomeExtras, ReminderWriteReceipt>

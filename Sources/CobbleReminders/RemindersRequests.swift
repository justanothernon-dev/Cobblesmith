import Foundation
import SmithCore

/// Which completion states a Reminder read returns.
public enum RemindersStateFilter: String, Sendable, Equatable, CaseIterable {
    case open, completed, all
}

/// Time selection accepted by `cobble reminders list --window`.
public enum RemindersWindow: Sendable, Equatable {
    case today, tomorrow, now
    /// `<N>d`: N local days starting today.
    case days(Int)
    /// `<N>h`: a rolling N hours starting now.
    case hours(Int)

    /// Parses `today`, `tomorrow`, `now`, `<N>d`, or `<N>h`.
    public init(parsing raw: String) throws {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch value {
        case "today": self = .today
        case "tomorrow": self = .tomorrow
        case "now": self = .now
        default:
            guard let unit = value.last, unit == "d" || unit == "h",
                  value.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }),
                  let count = Int(value.dropLast()), count > 0 else {
                throw SmithError(
                    code: "invalid_window", message: "Window must be today, tomorrow, now, <N>d, or <N>h.",
                    exitCode: .usageError
                )
            }
            self = unit == "d" ? .days(count) : .hours(count)
        }
    }
}

/// Filters, time selection, and paging for `cobble reminders list`.
public struct RemindersReadOptions: Sendable, Equatable {
    public var list: String?
    public var account: String?
    public var allLists: Bool
    public var section: String?
    public var tag: String?
    public var flaggedOnly: Bool
    public var state: RemindersStateFilter
    public var query: String?
    public var parent: String?
    public var window: RemindersWindow?
    public var overdue: Bool
    public var from: String?
    public var end: String?
    public var createdToday: Bool
    public var limit: Int?
    public var cursor: String?

    public init(
        list: String? = nil,
        account: String? = nil,
        allLists: Bool = false,
        section: String? = nil,
        tag: String? = nil,
        flaggedOnly: Bool = false,
        state: RemindersStateFilter = .open,
        query: String? = nil,
        parent: String? = nil,
        window: RemindersWindow? = nil,
        overdue: Bool = false,
        from: String? = nil,
        end: String? = nil,
        createdToday: Bool = false,
        limit: Int? = nil,
        cursor: String? = nil
    ) {
        self.list = list
        self.account = account
        self.allLists = allLists
        self.section = section
        self.tag = tag
        self.flaggedOnly = flaggedOnly
        self.state = state
        self.query = query
        self.parent = parent
        self.window = window
        self.overdue = overdue
        self.from = from
        self.end = end
        self.createdToday = createdToday
        self.limit = limit
        self.cursor = cursor
    }
}

/// A field `cobble reminders update --clear FIELD` removes.
public enum ReminderClearField: String, Sendable, Equatable, CaseIterable {
    case notes, due, start, alarms, location, section, parent, urls, tags, assignee
    case earlyReminder = "early-reminder"
    case `repeat`
    case messagingContact = "messaging-contact"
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

/// Location geofence input validated before any store call.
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
    public var title: String
    public var list: String?
    public var account: String?
    public var section: String?
    public var parentId: String?
    public var notes: String?
    public var due: String?
    public var start: String?
    public var priority: String?
    public var flagged: Bool?
    public var urgent: Bool?
    public var earlyReminder: String?
    public var alarms: [String] = []
    public var recurrence: String?
    public var recurrenceUntil: String?
    public var recurrenceCount: Int?
    public var location: ReminderLocationInput?
    public var urls: [String] = []
    public var tags: [String] = []
    public var subtasks: [ReminderSubtaskDraft] = []
    public var imagePaths: [String] = []
    public var assign: String?
    public var messagingContact: String?
    public var placement: ReminderPlacementSpec?

    public init(title: String) {
        self.title = title
    }
}

/// Request payload for `cobble reminders update`.
public struct ReminderUpdateRequest: Sendable, Equatable {
    public var targetId: String?
    public var matchTitle: String?
    public var list: String?
    public var account: String?
    public var newTitle: String?
    public var notes: String?
    public var clearNotes = false
    public var due: String?
    public var clearDue = false
    public var start: String?
    public var clearStart = false
    public var priority: String?
    public var flagged: Bool?
    public var urgent: Bool?
    public var earlyReminder: String?
    public var alarms: [String] = []
    public var clearAlarms = false
    public var recurrence: String?
    public var recurrenceUntil: String?
    public var recurrenceCount: Int?
    public var clearRecurrence = false
    public var location: ReminderLocationInput?
    public var clearLocation = false
    public var section: String?
    public var clearSection = false
    public var parentId: String?
    public var promoteToTopLevel = false
    public var addURLs: [String] = []
    public var replaceURLs: [String]?
    public var clearURLs = false
    public var addTags: [String] = []
    public var replaceTags: [String]?
    public var removeTags: [String] = []
    public var clearTags = false
    public var subtasks: [ReminderSubtaskDraft] = []
    public var imagePaths: [String] = []
    public var assign: String?
    public var unassign = false
    public var messagingContact: String?
    public var clearMessagingContact = false

    public init() {}
}

/// Request payload for `cobble reminders move`.
public struct ReminderMoveRequest: Sendable, Equatable {
    public var targetId: String?
    public var matchTitle: String?
    public var fromList: String?
    public var toList: String
    public var toAccount: String?
    public var toSection: String?

    public init(toList: String) {
        self.toList = toList
    }
}

/// Request payload for `cobble reminders reorder`.
public struct ReminderReorderRequest: Sendable, Equatable {
    public var targetId: String?
    public var matchTitle: String?
    public var list: String?
    public var placement: ReminderPlacementSpec

    public init(placement: ReminderPlacementSpec) {
        self.placement = placement
    }
}

/// Plural `complete`, `uncomplete`, or `delete` targets.
struct ReminderBatchRequest: Sendable {
    let action: String
    let targets: [String]
    let matchTitle: String?
    let list: String?
}

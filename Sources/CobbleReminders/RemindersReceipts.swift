import Foundation
import SmithCore

/// Request payload for `cobble reminders move`.
public struct ReminderMoveRequest: Sendable, Equatable {
    public let targetId: String?
    public let matchTitle: String?
    public let fromList: String?
    public let toList: String
    public let toAccount: String?
    public let toSection: String?
    public let allowCopy: Bool
    public let dryRun: Bool

    public init(
        targetId: String? = nil,
        matchTitle: String? = nil,
        fromList: String? = nil,
        toList: String,
        toAccount: String? = nil,
        toSection: String? = nil,
        allowCopy: Bool = false,
        dryRun: Bool = false
    ) {
        self.targetId = targetId
        self.matchTitle = matchTitle
        self.fromList = fromList
        self.toList = toList
        self.toAccount = toAccount
        self.toSection = toSection
        self.allowCopy = allowCopy
        self.dryRun = dryRun
    }
}

/// Request payload for `cobble reminders reorder`.
public struct ReminderReorderRequest: Sendable, Equatable {
    public let targetId: String?
    public let matchTitle: String?
    public let list: String?
    public let placement: ReminderPlacementSpec
    public let dryRun: Bool

    public init(
        targetId: String? = nil,
        matchTitle: String? = nil,
        list: String? = nil,
        placement: ReminderPlacementSpec,
        dryRun: Bool = false
    ) {
        self.targetId = targetId
        self.matchTitle = matchTitle
        self.list = list
        self.placement = placement
        self.dryRun = dryRun
    }
}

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
    public let untagged: Bool
    public let datePreset: String?
    public let dateFrom: String?
    public let dateTo: String?
    public let relativeRange: String?
    public let timeOfDay: String?
    public let priority: String?
    public let flagged: Bool?
    public internal(set) var location: ReminderLocationInput?
    public let vehicle: String?
    public internal(set) var includeLists: [String]
    public let excludeLists: [String]

    public init(
        match: String = "all",
        tags: [String] = [],
        untagged: Bool = false,
        datePreset: String? = nil,
        dateFrom: String? = nil,
        dateTo: String? = nil,
        relativeRange: String? = nil,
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
        self.untagged = untagged
        self.datePreset = datePreset
        self.dateFrom = dateFrom
        self.dateTo = dateTo
        self.relativeRange = relativeRange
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
public struct ReminderWriteReceipt: Codable, Sendable, Equatable, SmithJSONModel {
    public static let preservedFalseKeys: Set<String> = RemindersWriteOutput.preservedFalseKeys
    public static let preservedEmptyArrayKeys: Set<String> = ["committedFields"]
    public let action: String
    public let status: String
    public let id: String?
    public let previousId: String?
    public let title: String?
    public let listId: String?
    public let listTitle: String?
    public let account: String?
    public let dryRun: Bool
    public let deleted: Bool?
    public let retrySafe: Bool?
    public let moveMethod: String?
    public let orderedIds: [String]?
    public let subtaskIdMap: [String: String]?
    public let due: String?
    public let dueWeekday: String?
    public let start: String?
    public let startWeekday: String?
    // Only an uncertain write needs to distinguish an explicitly empty set of committed fields.
    private let encodedCommittedFields: [String]?
    public var committedFields: [String] { encodedCommittedFields ?? [] }

    private enum CodingKeys: String, CodingKey {
        case action, status, id, previousId, title, listId, listTitle, account, dryRun, deleted, retrySafe, moveMethod
        case orderedIds, subtaskIdMap, due, dueWeekday, start, startWeekday, failedFields, changes, reminder
        case warning, hint, nextCommand, error
        case encodedCommittedFields = "committedFields"
    }
    public let failedFields: [String]
    public let changes: [ReminderFieldChange]
    public let reminder: ReminderRecord?
    public let warning: String?
    public let hint: String?
    public let nextCommand: String?
    public let error: ReminderInlineError?

    public init(
        action: String,
        status: String = "verified",
        id: String? = nil,
        previousId: String? = nil,
        title: String? = nil,
        listId: String? = nil,
        listTitle: String? = nil,
        account: String? = nil,
        dryRun: Bool = false,
        deleted: Bool? = nil,
        retrySafe: Bool? = nil,
        moveMethod: String? = nil,
        subtaskIdMap: [String: String]? = nil,
        due: String? = nil,
        dueWeekday: String? = nil,
        start: String? = nil,
        startWeekday: String? = nil,
        committedFields: [String] = [],
        failedFields: [String] = [],
        changes: [ReminderFieldChange] = [],
        reminder: ReminderRecord? = nil,
        warning: String? = nil,
        hint: String? = nil,
        nextCommand: String? = nil,
        error: ReminderInlineError? = nil
    ) {
        self.init(action: action, status: status, id: id, previousId: previousId, title: title, listId: listId,
                  listTitle: listTitle, account: account, dryRun: dryRun, deleted: deleted, retrySafe: retrySafe,
                  moveMethod: moveMethod, orderedIds: nil, subtaskIdMap: subtaskIdMap, due: due, dueWeekday: dueWeekday,
                  start: start, startWeekday: startWeekday, committedFields: committedFields,
                  failedFields: failedFields,
                  changes: changes, reminder: reminder, warning: warning, hint: hint, nextCommand: nextCommand,
                  error: error)
    }

    public init(
        action: String,
        status: String = "verified",
        id: String? = nil,
        previousId: String? = nil,
        title: String? = nil,
        listId: String? = nil,
        listTitle: String? = nil,
        account: String? = nil,
        dryRun: Bool = false,
        deleted: Bool? = nil,
        retrySafe: Bool? = nil,
        moveMethod: String? = nil,
        orderedIds: [String]? = nil,
        subtaskIdMap: [String: String]? = nil,
        due: String? = nil,
        dueWeekday: String? = nil,
        start: String? = nil,
        startWeekday: String? = nil,
        committedFields: [String] = [],
        failedFields: [String] = [],
        changes: [ReminderFieldChange] = [],
        reminder: ReminderRecord? = nil,
        warning: String? = nil,
        hint: String? = nil,
        nextCommand: String? = nil,
        error: ReminderInlineError? = nil
    ) {
        self.action = action
        self.status = status
        self.id = id
        self.previousId = previousId
        self.title = title
        self.listId = listId
        self.listTitle = listTitle
        self.account = account
        self.dryRun = dryRun
        self.deleted = deleted
        self.retrySafe = retrySafe
        self.moveMethod = moveMethod
        self.orderedIds = orderedIds
        self.subtaskIdMap = subtaskIdMap
        self.due = due
        self.dueWeekday = dueWeekday
        self.start = start
        self.startWeekday = startWeekday
        encodedCommittedFields = status == "uncertain" || !committedFields.isEmpty ? committedFields : nil
        self.failedFields = failedFields
        self.changes = changes
        self.reminder = reminder
        self.warning = warning
        self.hint = hint
        self.nextCommand = nextCommand
        self.error = error
    }
}

/// Typed write output carrying `RemindersMeta`, `ReminderWriteReceipt` items, and CLI exit code.
public struct RemindersWriteOutput: Sendable, Equatable, SmithRenderablePage {
    public static let preservedFalseKeys: Set<String> = ["dryRun", "deleted", "retrySafe", "completed"]

    public let meta: RemindersMeta
    public let results: [ReminderWriteReceipt]
    public let exitCode: SmithExitCode

    public init(meta: RemindersMeta, results: [ReminderWriteReceipt], exitCode: SmithExitCode = .success) {
        self.meta = meta
        self.results = results
        self.exitCode = exitCode
    }

    public func renderOutcomePage() throws -> PermissionHostOneShotResult {
        let json = try SmithJSON.encodeToString(SmithEnvelope(meta: meta, results: results))
        return PermissionHostOneShotResult(exitCode: exitCode.rawValue, stdout: Data((json + "\n").utf8))
    }
}

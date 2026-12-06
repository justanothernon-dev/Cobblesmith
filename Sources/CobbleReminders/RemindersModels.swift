import Foundation
import SmithCore

/// Read-path fidelity indicator reported in `RemindersMeta`.
public enum RemindersReadFidelity: String, Codable, Sendable, Equatable {
    case sqliteFull = "sqlite_full"
    case eventKitLimited = "eventkit_limited"
    case reminderKitDeleted = "reminderkit_deleted"
}

/// Resolved window bounds reported on date-window Reminder queries.
public struct RemindersWindowBounds: Codable, Sendable, Equatable {
    public let kind: String
    public let start: String?
    public let end: String?

    public init(kind: String, start: String? = nil, end: String? = nil) {
        self.kind = kind
        self.start = start
        self.end = end
    }
}

/// Envelope metadata emitted by `cobble reminders` commands.
public struct RemindersMeta: Codable, Sendable, Equatable {
    public let command: String
    public let version: String?
    public let commit: String?
    public let fidelity: RemindersReadFidelity?
    public let storesRead: [String]
    public let storesSkipped: [String]
    public let partial: Bool
    public let partialFailure: Bool
    public let warnings: [String]
    public let nextCursor: String?
    public let query: String?
    public let window: RemindersWindowBounds?
    public let dryRun: Bool

    public init(
        command: String,
        version: String? = SmithCore.version,
        commit: String? = SmithCore.buildCommit,
        fidelity: RemindersReadFidelity? = nil,
        storesRead: [String] = [],
        storesSkipped: [String] = [],
        partial: Bool = false,
        partialFailure: Bool = false,
        warnings: [String] = [],
        nextCursor: String? = nil,
        query: String? = nil,
        window: RemindersWindowBounds? = nil,
        dryRun: Bool = false
    ) {
        self.command = command
        self.version = version
        self.commit = commit
        self.fidelity = fidelity
        self.storesRead = storesRead
        self.storesSkipped = storesSkipped
        self.partial = partial
        self.partialFailure = partialFailure
        self.warnings = warnings
        self.nextCursor = nextCursor
        self.query = query
        self.window = window
        self.dryRun = dryRun
    }
}

/// Typed read result wrapper emitted by `RemindersReadService`.
public struct RemindersReadOutput<Item: Codable & Sendable & Equatable>: Sendable, Equatable, SmithRenderablePage {
    public let meta: RemindersMeta
    public let results: [Item]
    public let exitCode: SmithExitCode

    public init(meta: RemindersMeta, results: [Item], exitCode: SmithExitCode = .success) {
        self.meta = meta
        self.results = results
        self.exitCode = exitCode
    }

    public func renderOutcomePage() throws -> PermissionHostOneShotResult {
        let json = try SmithJSON.encodeToString(SmithEnvelope(meta: meta, results: results))
        return PermissionHostOneShotResult(exitCode: exitCode.rawValue, stdout: Data((json + "\n").utf8))
    }
}

/// Shared `SmithJSONModel` preservation rules for all `cobble reminders` read record types.
public protocol RemindersReadJSONModel: SmithJSONModel {}

public extension RemindersReadJSONModel {
    static var preservedFalseKeys: Set<String> {
        ["partial", "completed", "flagged", "urgent", "notesTruncated", "verified", "allDay", "pinned", "shared",
         "currentUser"]
    }

    static var preservedEmptyArrayKeys: Set<String> { ["subtasks"] }
}

extension ReminderRecord: RemindersReadJSONModel {}
extension ReminderListRecord: RemindersReadJSONModel {}
extension ReminderGroupRecord: RemindersReadJSONModel {}
extension ReminderSectionSummary: RemindersReadJSONModel {}
extension ReminderTagRecord: RemindersReadJSONModel {}
extension ReminderSmartListRecord: RemindersReadJSONModel {}
extension ReminderTemplateRecord: RemindersReadJSONModel {}
extension DeletedReminderRecord: RemindersReadJSONModel {}
extension ReminderShareeRecord: RemindersReadJSONModel {}

/// Summary of a Section inside a Reminder List or Template.
public struct ReminderSectionSummary: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let listId: String?

    public init(id: String, title: String, listId: String? = nil) {
        self.id = id
        self.title = title
        self.listId = listId
    }
}

/// Verified or unverified attachment metadata on a Reminder.
public struct ReminderAttachmentRecord: Codable, Sendable, Equatable {
    public let kind: String
    public let filename: String?
    public let uti: String?
    public let byteSize: Int64?
    public let width: Int64?
    public let height: Int64?
    public let sha512: String?
    public let path: String?
    public let verified: Bool

    public init(
        kind: String,
        filename: String? = nil,
        uti: String? = nil,
        byteSize: Int64? = nil,
        width: Int64? = nil,
        height: Int64? = nil,
        sha512: String? = nil,
        path: String? = nil,
        verified: Bool = false
    ) {
        self.kind = kind
        self.filename = filename
        self.uti = uti
        self.byteSize = byteSize
        self.width = width
        self.height = height
        self.sha512 = sha512
        self.path = path
        self.verified = verified
    }
}

/// Structured Early Reminder offset anchored to a Reminder's due date.
public struct ReminderEarlyAlertRecord: Codable, Sendable, Equatable {
    public let unit: String
    public let value: Int
    public let label: String

    public init(unit: String, value: Int, label: String) {
        self.unit = unit
        self.value = value
        self.label = label
    }
}

/// Structured recurrence rule summary on a Reminder.
public struct ReminderRecurrenceRecord: Codable, Sendable, Equatable {
    public let frequency: String
    public let interval: Int
    public let daysOfWeek: [String]
    public let daysOfMonth: [Int]
    public let monthsOfYear: [Int]
    public let setPositions: [Int]
    public let count: Int?
    public let endDate: String?

    public init(
        frequency: String,
        interval: Int = 1,
        daysOfWeek: [String] = [],
        daysOfMonth: [Int] = [],
        monthsOfYear: [Int] = [],
        setPositions: [Int] = [],
        count: Int? = nil,
        endDate: String? = nil
    ) {
        self.frequency = frequency
        self.interval = interval
        self.daysOfWeek = daysOfWeek
        self.daysOfMonth = daysOfMonth
        self.monthsOfYear = monthsOfYear
        self.setPositions = setPositions
        self.count = count
        self.endDate = endDate
    }
}

/// Alarm or geofence trigger attached to a Reminder.
public struct ReminderAlarmRecord: Codable, Sendable, Equatable {
    public let kind: String
    public let absoluteDate: String?
    public let relativeOffsetSeconds: Int?
    public let locationTitle: String?
    public let latitude: Double?
    public let longitude: Double?
    public let radiusMeters: Double?
    public let proximity: String?

    public init(
        kind: String,
        absoluteDate: String? = nil,
        relativeOffsetSeconds: Int? = nil,
        locationTitle: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        radiusMeters: Double? = nil,
        proximity: String? = nil
    ) {
        self.kind = kind
        self.absoluteDate = absoluteDate
        self.relativeOffsetSeconds = relativeOffsetSeconds
        self.locationTitle = locationTitle
        self.latitude = latitude
        self.longitude = longitude
        self.radiusMeters = radiusMeters
        self.proximity = proximity
    }
}

/// Sharee on a shared Reminder List.
public struct ReminderShareeRecord: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let address: String?
    public let status: Int?
    public let accessLevel: Int?
    public let currentUser: Bool

    public init(
        id: String,
        name: String,
        address: String? = nil,
        status: Int? = nil,
        accessLevel: Int? = nil,
        currentUser: Bool = false
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.status = status
        self.accessLevel = accessLevel
        self.currentUser = currentUser
    }
}

/// Shared-list assignment summary on a Reminder.
public struct ReminderAssignmentRecord: Codable, Sendable, Equatable {
    public let assigneeId: String
    public let assigneeName: String
    public let originatorId: String?
    public let originatorName: String?

    public init(
        assigneeId: String,
        assigneeName: String,
        originatorId: String? = nil,
        originatorName: String? = nil
    ) {
        self.assigneeId = assigneeId
        self.assigneeName = assigneeName
        self.originatorId = originatorId
        self.originatorName = originatorName
    }
}

/// Inline Subtask summary embedded on a returned parent Reminder.
public struct ReminderSubtaskSummary: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let completed: Bool
    public let dueDate: String?
    public let allDay: Bool
    public let priority: String?
    public let flagged: Bool
    public let tags: [String]

    public init(
        id: String,
        title: String,
        completed: Bool = false,
        dueDate: String? = nil,
        allDay: Bool = false,
        priority: String? = nil,
        flagged: Bool = false,
        tags: [String] = []
    ) {
        self.id = id
        self.title = title
        self.completed = completed
        self.dueDate = dueDate
        self.allDay = allDay
        self.priority = priority
        self.flagged = flagged
        self.tags = tags
    }
}

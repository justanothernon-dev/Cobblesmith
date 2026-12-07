import Foundation
import SmithCore

/// Read-path fidelity indicator reported in `RemindersOutcomeExtras` when non-default.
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

/// Domain-specific line-1 outcome extras emitted by `cobble reminders` read commands.
public struct RemindersOutcomeExtras: SmithDomainOutcomeExtras, Codable {
    public let fidelity: RemindersReadFidelity?
    public let storesSkipped: [String]?
    public let window: RemindersWindowBounds?

    public init(
        fidelity: RemindersReadFidelity? = nil,
        storesSkipped: [String]? = nil,
        window: RemindersWindowBounds? = nil
    ) {
        self.fidelity = fidelity == .sqliteFull ? nil : fidelity
        self.storesSkipped = storesSkipped.flatMap { $0.isEmpty ? nil : $0 }
        self.window = window
    }
}

/// Summary of a Section inside a Reminder List or Template.
public struct ReminderSectionSummary: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let listId: String?

    private enum CodingKeys: String, CodingKey { case id, title, listId }

    public init(id: String, title: String, listId: String? = nil) {
        self.id = id
        self.title = title
        self.listId = listId?.isEmpty == true ? nil : listId
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try box.decode(String.self, forKey: .id),
            title: try box.decodeIfPresent(String.self, forKey: .title) ?? "",
            listId: try box.decodeIfPresent(String.self, forKey: .listId)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(id, forKey: .id)
        if !title.isEmpty { try box.encode(title, forKey: .title) }
        if let listId, !listId.isEmpty { try box.encode(listId, forKey: .listId) }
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
    public let daysOfWeek: [String]?
    public let daysOfMonth: [Int]?
    public let monthsOfYear: [Int]?
    public let setPositions: [Int]?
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
        self.daysOfWeek = daysOfWeek.isEmpty ? nil : daysOfWeek.map { RecurrenceWeekday(token: $0)?.token ?? $0 }
        self.daysOfMonth = daysOfMonth.isEmpty ? nil : daysOfMonth
        self.monthsOfYear = monthsOfYear.isEmpty ? nil : monthsOfYear
        self.setPositions = setPositions.isEmpty ? nil : setPositions
        self.count = count
        self.endDate = endDate
    }

    public init(from decoder: any Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            frequency: try data.decode(String.self, forKey: .frequency),
            interval: try data.decode(Int.self, forKey: .interval),
            daysOfWeek: try data.decodeIfPresent([String].self, forKey: .daysOfWeek) ?? [],
            daysOfMonth: try data.decodeIfPresent([Int].self, forKey: .daysOfMonth) ?? [],
            monthsOfYear: try data.decodeIfPresent([Int].self, forKey: .monthsOfYear) ?? [],
            setPositions: try data.decodeIfPresent([Int].self, forKey: .setPositions) ?? [],
            count: try data.decodeIfPresent(Int.self, forKey: .count),
            endDate: try data.decodeIfPresent(String.self, forKey: .endDate)
        )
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
    public let currentUser: Bool?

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
        self.currentUser = currentUser ? true : nil
    }
}

/// Shared-list assignment summary on a Reminder.
public struct ReminderAssignmentRecord: Codable, Sendable, Equatable {
    public let assigneeId: String
    public let assigneeName: String?
    public let originatorId: String?
    public let originatorName: String?

    public init(
        assigneeId: String,
        assigneeName: String? = nil,
        originatorId: String? = nil,
        originatorName: String? = nil
    ) {
        self.assigneeId = assigneeId
        self.assigneeName = assigneeName?.isEmpty == true ? nil : assigneeName
        self.originatorId = originatorId?.isEmpty == true ? nil : originatorId
        self.originatorName = originatorName?.isEmpty == true ? nil : originatorName
    }
}

/// Inline Subtask summary embedded on a returned parent Reminder.
public struct ReminderSubtaskSummary: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let completed: Bool?
    public let dueDate: String?
    public let allDay: Bool?
    public let priority: String?
    public let flagged: Bool?
    public let tags: [String]?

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
        self.completed = completed ? true : nil
        self.dueDate = dueDate
        self.allDay = allDay ? true : nil
        self.priority = priority == "none" ? nil : priority
        self.flagged = flagged ? true : nil
        self.tags = tags.isEmpty ? nil : tags
    }
}

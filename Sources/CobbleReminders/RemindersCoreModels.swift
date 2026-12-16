import Foundation
import SmithCore

/// Read-only authorization state for Apple Reminders access without triggering OS prompts.
public enum RemindersAccessStatus: String, Codable, Sendable, Equatable {
    case granted
    case writeOnly = "write_only"
    case notDetermined = "not_determined"
    case denied
    case restricted
}

/// Metadata-only Objective-C runtime selector probe result reported by `cobble doctor`.
public struct RemindersSelectorProbe: Codable, Sendable, Equatable {
    public let capability: String
    public let className: String
    public let selectorName: String
    public let isClassMethod: Bool
    public let available: Bool
    public let optional: Bool

    public init(
        capability: String,
        className: String,
        selectorName: String,
        isClassMethod: Bool = false,
        available: Bool,
        optional: Bool = false
    ) {
        self.capability = capability
        self.className = className
        self.selectorName = selectorName
        self.isClassMethod = isClassMethod
        self.available = available
        self.optional = optional
    }
}

/// Passive `CReminderKit` runtime capability report surfaced by `cobble doctor`.
public struct RemindersRuntimeHealth: Codable, Sendable, Equatable {
    public let frameworkLoaded: Bool
    public let frameworkPath: String?
    public let capabilities: [String]
    public let missingRequired: [String]
    public let missingOptional: [String]
    public let probes: [RemindersSelectorProbe]

    public init(
        frameworkLoaded: Bool,
        frameworkPath: String? = nil,
        capabilities: [String] = [],
        missingRequired: [String] = [],
        missingOptional: [String] = [],
        probes: [RemindersSelectorProbe] = []
    ) {
        self.frameworkLoaded = frameworkLoaded
        self.frameworkPath = frameworkPath
        self.capabilities = capabilities
        self.missingRequired = missingRequired
        self.missingOptional = missingOptional
        self.probes = probes
    }

    /// The report `cobble doctor` shows: no framework path and no per-selector probes.
    public var compact: Self {
        Self(
            frameworkLoaded: frameworkLoaded,
            capabilities: capabilities,
            missingRequired: missingRequired,
            missingOptional: missingOptional
        )
    }

    private enum CodingKeys: String, CodingKey {
        case frameworkLoaded, frameworkPath, capabilities, missingRequired, missingOptional, probes
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        frameworkLoaded = try box.decode(Bool.self, forKey: .frameworkLoaded)
        frameworkPath = try box.decodeIfPresent(String.self, forKey: .frameworkPath)
        capabilities = try box.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        missingRequired = try box.decodeIfPresent([String].self, forKey: .missingRequired) ?? []
        missingOptional = try box.decodeIfPresent([String].self, forKey: .missingOptional) ?? []
        probes = try box.decodeIfPresent([RemindersSelectorProbe].self, forKey: .probes) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(frameworkLoaded, forKey: .frameworkLoaded)
        try box.encodeIfPresent(frameworkPath, forKey: .frameworkPath)
        if !capabilities.isEmpty { try box.encode(capabilities, forKey: .capabilities) }
        if !missingRequired.isEmpty { try box.encode(missingRequired, forKey: .missingRequired) }
        if !missingOptional.isEmpty { try box.encode(missingOptional, forKey: .missingOptional) }
        if !probes.isEmpty { try box.encode(probes, forKey: .probes) }
    }
}

/// Native Reminder priority bands shared by SQLite reads and ReminderKit readback and writes.
enum RemindersPriority {
    /// Maps a native priority (1-4 high, 5 medium, 6-9 low, otherwise none) to its name.
    static func name<Value: BinaryInteger>(_ value: Value?) -> String? {
        switch Int(value ?? 0) {
        case 1...4: "high"
        case 5: "medium"
        case 6...9: "low"
        default: nil
        }
    }

    /// Maps a validated priority name to the native value ReminderKit stores (`none` is 0).
    static func native(_ name: String) -> Int {
        ["high": 1, "medium": 5, "low": 9][name.lowercased()] ?? 0
    }
}

public extension ReminderEarlyAlertRecord {
    /// Builds the shared signed Early Reminder shape from a native due-date delta: unit 0...4 (minute, hour, day,
    /// week, month) and a signed count, negative before the due date, positive after it, and zero at due time.
    static func fromDelta(unit: Int, count: Int) -> ReminderEarlyAlertRecord? {
        let units = ["minute", "hour", "day", "week", "month"]
        guard units.indices.contains(unit), count != .min else { return nil }
        let name = units[unit]
        let amount = abs(count)
        guard amount != 0 else { return .init(unit: name, value: 0, label: "at due time") }
        let label = "\(amount) \(name)\(amount == 1 ? "" : "s") \(count < 0 ? "before" : "after")"
        return .init(unit: name, value: amount, label: label)
    }

    /// Whether this Early Reminder fires strictly before the due date.
    var isBefore: Bool {
        value > 0 && label.hasSuffix(" before")
    }

    /// Computes the calendar date when a `"before"` Early Reminder fires relative to `dueDate`.
    func fireDate(relativeTo dueDate: Date, calendar: Calendar) -> Date? {
        guard isBefore else { return nil }
        let component: Calendar.Component
        switch unit {
        case "minute": component = .minute
        case "hour": component = .hour
        case "day": component = .day
        case "week": component = .weekOfYear
        case "month": component = .month
        default: return nil
        }
        return calendar.date(byAdding: component, value: -value, to: dueDate)
    }
}

/// Configured default Reminder List target under `"reminders.defaultList"` (string title or object with account).
public struct CobbleRemindersDefaultTarget: Codable, Sendable, Equatable {
    public let title: String
    public let account: String?

    public init(title: String, account: String? = nil) {
        self.title = title
        self.account = account
    }

    private enum CodingKeys: String, CodingKey {
        case title
        case account
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let title = try? single.decode(String.self) {
            self.title = title
            self.account = nil
            return
        }
        let raw = try decoder.container(keyedBy: AnyKey.self)
        for key in raw.allKeys where CodingKeys(rawValue: key.stringValue) == nil {
            throw DecodingError.dataCorruptedError(
                forKey: key, in: raw, debugDescription: "Unknown key '\(key.stringValue)' in reminders.defaultList."
            )
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        self.account = try container.decodeIfPresent(String.self, forKey: .account)
    }
}

/// Reminders-specific user defaults nested under `"reminders"` in `~/.config/cobble/config.json`.
public struct CobbleRemindersConfig: Codable, Sendable, Equatable {
    public let defaultList: CobbleRemindersDefaultTarget?
    public let lists: [String]?
    public let excludeLists: [String]?

    public init(
        defaultList: CobbleRemindersDefaultTarget? = nil,
        lists: [String]? = nil,
        excludeLists: [String]? = nil
    ) {
        self.defaultList = defaultList
        self.lists = lists
        self.excludeLists = excludeLists
    }

    private enum CodingKeys: String, CodingKey {
        case defaultList
        case lists
        case excludeLists
    }

    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: AnyKey.self)
        for key in raw.allKeys where CodingKeys(rawValue: key.stringValue) == nil {
            throw DecodingError.dataCorruptedError(
                forKey: key, in: raw, debugDescription: "Unknown key '\(key.stringValue)' in reminders config."
            )
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.defaultList = try container.decodeIfPresent(CobbleRemindersDefaultTarget.self, forKey: .defaultList)
        self.lists = try container.decodeIfPresent([String].self, forKey: .lists)
        self.excludeLists = try container.decodeIfPresent([String].self, forKey: .excludeLists)
    }
}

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
    public let remStoreInstantiated: Bool
    public let saveCalled: Bool
    public let probes: [RemindersSelectorProbe]

    public init(
        frameworkLoaded: Bool,
        frameworkPath: String? = nil,
        capabilities: [String] = [],
        missingRequired: [String] = [],
        missingOptional: [String] = [],
        remStoreInstantiated: Bool = false,
        saveCalled: Bool = false,
        probes: [RemindersSelectorProbe] = []
    ) {
        self.frameworkLoaded = frameworkLoaded
        self.frameworkPath = frameworkPath
        self.capabilities = capabilities
        self.missingRequired = missingRequired
        self.missingOptional = missingOptional
        self.remStoreInstantiated = remStoreInstantiated
        self.saveCalled = saveCalled
        self.probes = probes
    }

    public func with(view: OutputView) -> Self {
        guard view == .summary else { return self }
        return Self(
            frameworkLoaded: frameworkLoaded,
            frameworkPath: nil,
            capabilities: capabilities,
            missingRequired: missingRequired,
            missingOptional: missingOptional,
            remStoreInstantiated: remStoreInstantiated,
            saveCalled: saveCalled,
            probes: []
        )
    }

    private enum CodingKeys: String, CodingKey {
        case frameworkLoaded, frameworkPath, capabilities, missingRequired, missingOptional
        case remStoreInstantiated, saveCalled, probes
    }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        frameworkLoaded = try box.decode(Bool.self, forKey: .frameworkLoaded)
        frameworkPath = try box.decodeIfPresent(String.self, forKey: .frameworkPath)
        capabilities = try box.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        missingRequired = try box.decodeIfPresent([String].self, forKey: .missingRequired) ?? []
        missingOptional = try box.decodeIfPresent([String].self, forKey: .missingOptional) ?? []
        remStoreInstantiated = try box.decodeIfPresent(Bool.self, forKey: .remStoreInstantiated) ?? false
        saveCalled = try box.decodeIfPresent(Bool.self, forKey: .saveCalled) ?? false
        probes = try box.decodeIfPresent([RemindersSelectorProbe].self, forKey: .probes) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(frameworkLoaded, forKey: .frameworkLoaded)
        try box.encodeIfPresent(frameworkPath, forKey: .frameworkPath)
        if !capabilities.isEmpty { try box.encode(capabilities, forKey: .capabilities) }
        if !missingRequired.isEmpty { try box.encode(missingRequired, forKey: .missingRequired) }
        if !missingOptional.isEmpty { try box.encode(missingOptional, forKey: .missingOptional) }
        try box.encode(remStoreInstantiated, forKey: .remStoreInstantiated)
        try box.encode(saveCalled, forKey: .saveCalled)
        if !probes.isEmpty { try box.encode(probes, forKey: .probes) }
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

import Foundation

/// Messages-specific user defaults nested under `"messages"` in `~/.config/cobble/config.json`.
public struct CobbleMessagesConfig: Codable, Sendable, Equatable {
    public static let `default` = CobbleMessagesConfig()

    public let autoMarkRead: Bool
    public let defaultDryRun: Bool
    public let writeHostIdleTimeout: String?
    public let secondaryIdleTimeout: String
    public let primaryInstance: Bool

    public init(
        autoMarkRead: Bool = true,
        defaultDryRun: Bool = false,
        writeHostIdleTimeout: String? = nil,
        secondaryIdleTimeout: String = "30m",
        primaryInstance: Bool = false
    ) {
        self.secondaryIdleTimeout = secondaryIdleTimeout
        self.primaryInstance = primaryInstance
        self.autoMarkRead = autoMarkRead
        self.defaultDryRun = defaultDryRun
        self.writeHostIdleTimeout = writeHostIdleTimeout
    }

    public var resolvedSecondaryIdleSeconds: Int? {
        SmithDurationParser.seconds(secondaryIdleTimeout, fallback: 1800)
    }

    private enum CodingKeys: String, CodingKey {
        case secondaryIdleTimeout
        case primaryInstance
        case autoMarkRead
        case defaultDryRun
        case writeHostIdleTimeout
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.default
        secondaryIdleTimeout = try container.decodeIfPresent(String.self, forKey: .secondaryIdleTimeout)
            ?? defaults.secondaryIdleTimeout
        primaryInstance = try container.decodeIfPresent(Bool.self, forKey: .primaryInstance) ?? defaults.primaryInstance
        self.autoMarkRead = try container.decodeIfPresent(Bool.self, forKey: .autoMarkRead) ?? defaults.autoMarkRead
        self.defaultDryRun = try container.decodeIfPresent(Bool.self, forKey: .defaultDryRun) ?? defaults.defaultDryRun
        self.writeHostIdleTimeout = try container.decodeIfPresent(String.self, forKey: .writeHostIdleTimeout)
    }
}

/// Day of the week used in Calendar selection rules (`mon` through `sun`).
public enum CalendarWeekday: String, Codable, Sendable, Equatable, CaseIterable, Hashable {
    case mon
    case tue
    case wed
    case thu
    case fri
    case sat
    case sun

    /// Matches `Foundation.Calendar.Component.weekday` (Sunday = 1 ... Saturday = 7).
    public var calendarWeekdayNumber: Int {
        switch self {
        case .sun: 1
        case .mon: 2
        case .tue: 3
        case .wed: 4
        case .thu: 5
        case .fri: 6
        case .sat: 7
        }
    }
}

/// Configured Calendar selection entry under `"calendar.calendars"`.
public struct CobbleCalendarSelectionRule: Codable, Sendable, Equatable {
    public let title: String
    public let source: String?
    public let days: [CalendarWeekday]?

    public init(title: String, source: String? = nil, days: [CalendarWeekday]? = nil) {
        self.title = title
        self.source = source
        self.days = days
    }
}

/// Configured default write target under `"calendar.defaultCalendar"` (string title or object with optional source).
public struct CobbleCalendarDefaultTarget: Codable, Sendable, Equatable {
    public let title: String
    public let source: String?

    public init(title: String, source: String? = nil) {
        self.title = title
        self.source = source
    }

    private enum CodingKeys: String, CodingKey {
        case title
        case source
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let title = try? single.decode(String.self) {
            self.title = title
            self.source = nil
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        self.source = try container.decodeIfPresent(String.self, forKey: .source)
    }
}

/// Calendar-specific user defaults nested under `"calendar"` in `~/.config/cobble/config.json`.
public struct CobbleCalendarConfig: Codable, Sendable, Equatable {
    public let calendars: [CobbleCalendarSelectionRule]?
    public let defaultCalendar: CobbleCalendarDefaultTarget?

    public init(
        calendars: [CobbleCalendarSelectionRule]? = nil,
        defaultCalendar: CobbleCalendarDefaultTarget? = nil
    ) {
        self.calendars = calendars
        self.defaultCalendar = defaultCalendar
    }
}

/// Persistent user configuration loaded from `~/.config/cobble/config.json`.
public struct SmithConfig: Codable, Sendable, Equatable {
    public static let `default` = SmithConfig()

    public let hostIdleTimeout: String?
    public let direct: Bool
    public let writeHostIdleSeconds: Int
    public let messages: CobbleMessagesConfig
    public let calendar: CobbleCalendarConfig?
    public let domainConfigs: [String: Data]

    public init(
        direct: Bool = false,
        hostIdleTimeout: String? = nil,
        writeHostIdleSeconds: Int = 7200,
        messages: CobbleMessagesConfig = .default,
        calendar: CobbleCalendarConfig? = nil,
        domainConfigs: [String: Data] = [:]
    ) {
        self.hostIdleTimeout = hostIdleTimeout
        self.direct = direct
        self.writeHostIdleSeconds = writeHostIdleSeconds
        self.messages = messages
        self.calendar = calendar
        self.domainConfigs = domainConfigs
    }

    public func domainConfig<T: Decodable>(_ type: T.Type, for id: String) -> T? {
        guard let data = domainConfigs[id] else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case hostIdleTimeout, direct, writeHostIdleSeconds, messages, calendar
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self.default
        hostIdleTimeout = try container.decodeIfPresent(String.self, forKey: .hostIdleTimeout)
        self.direct = try container.decodeIfPresent(Bool.self, forKey: .direct) ?? defaults.direct
        self.writeHostIdleSeconds = try container.decodeIfPresent(
            Int.self,
            forKey: .writeHostIdleSeconds
        ) ?? defaults.writeHostIdleSeconds
        self.messages = try container.decodeIfPresent(
            CobbleMessagesConfig.self,
            forKey: .messages
        ) ?? defaults.messages
        self.calendar = try container.decodeIfPresent(
            CobbleCalendarConfig.self,
            forKey: .calendar
        )

        let known = Set(CodingKeys.allCases.map(\.rawValue))
        let dynamic = try decoder.container(keyedBy: DynamicCodingKey.self)
        var extras: [String: Data] = [:]
        let encoder = JSONEncoder()
        for key in dynamic.allKeys where !known.contains(key.stringValue) {
            if let value = try? dynamic.decode(JSONValue.self, forKey: key),
               let encoded = try? encoder.encode(value) {
                extras[key.stringValue] = encoded
            }
        }
        self.domainConfigs = extras
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(hostIdleTimeout, forKey: .hostIdleTimeout)
        try container.encode(direct, forKey: .direct)
        try container.encode(writeHostIdleSeconds, forKey: .writeHostIdleSeconds)
        try container.encode(messages, forKey: .messages)
        try container.encodeIfPresent(calendar, forKey: .calendar)

        var dynamic = encoder.container(keyedBy: DynamicCodingKey.self)
        let decoder = JSONDecoder()
        for key in domainConfigs.keys.sorted() {
            if let data = domainConfigs[key],
               let value = try? decoder.decode(JSONValue.self, from: data) {
                try dynamic.encode(value, forKey: DynamicCodingKey(key))
            }
        }
    }

    /// Resolves effective idle timeout in seconds (`nil` when `writeHostIdleTimeout` is `"never"`).
    /// Falls back to `writeHostIdleSeconds` when `writeHostIdleTimeout` is unset or unparseable;
    /// `SmithConfigLoader.load` rejects unparseable values before they reach here.
    public var resolvedWriteHostIdleSeconds: Int? {
        SmithDurationParser.seconds(messages.writeHostIdleTimeout, fallback: writeHostIdleSeconds)
    }

    public var resolvedHostIdleSeconds: Int? {
        SmithDurationParser.seconds(hostIdleTimeout, fallback: resolvedWriteHostIdleSeconds)
    }

    public func applyingOverrides(
        direct: Bool? = nil,
        writeHostIdleSeconds: Int? = nil,
        autoMarkRead: Bool? = nil,
        defaultDryRun: Bool? = nil,
        writeHostIdleTimeout: String? = nil
    ) -> SmithConfig {
        SmithConfig(
            direct: direct ?? self.direct,
            hostIdleTimeout: hostIdleTimeout,
            writeHostIdleSeconds: writeHostIdleSeconds ?? self.writeHostIdleSeconds,
            messages: CobbleMessagesConfig(
                autoMarkRead: autoMarkRead ?? self.messages.autoMarkRead,
                defaultDryRun: defaultDryRun ?? self.messages.defaultDryRun,
                writeHostIdleTimeout: writeHostIdleTimeout ?? self.messages.writeHostIdleTimeout,
                secondaryIdleTimeout: messages.secondaryIdleTimeout,
                primaryInstance: messages.primaryInstance
            ),
            calendar: self.calendar,
            domainConfigs: self.domainConfigs
        )
    }
}

/// Loads `SmithConfig` from disk with safe defaults when absent and structured errors on invalid JSON.
public enum SmithConfigLoader {
    public static var defaultURL: URL {
        defaultURL(environment: ProcessInfo.processInfo.environment)
    }

    public static func defaultURL(environment: [String: String]) -> URL {
        SmithPaths.homeDirectoryURL(environment: environment)
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("cobble", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    public static func load(from url: URL? = nil, registry: DomainRegistry = .shared) throws -> SmithConfig {
        let targetURL = url ?? defaultURL
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            return .default
        }

        let data: Data
        do {
            data = try Data(contentsOf: targetURL)
        } catch {
            throw SmithError(
                code: "invalid_config",
                message: "Unable to read configuration at \(targetURL.path): \(error.localizedDescription)",
                exitCode: .permissionOrGuardBlocked,
                remediation: "Check file permissions on \(targetURL.path) or remove the file to use defaults."
            )
        }

        let config: SmithConfig
        do {
            config = try JSONDecoder().decode(SmithConfig.self, from: data)
        } catch {
            throw SmithError(
                code: "invalid_config",
                message: "Malformed JSON configuration at \(targetURL.path): \(error.localizedDescription)",
                exitCode: .usageError,
                remediation: "Fix the JSON syntax in \(targetURL.path) or remove the file to use defaults."
            )
        }
        guard config.writeHostIdleSeconds >= 0 else {
            throw SmithError(code: "invalid_config", message: "writeHostIdleSeconds must be nonnegative.",
                              exitCode: .usageError)
        }
        try validateTimeouts(config, at: targetURL)
        if let calendar = config.calendar {
            try validateCalendar(calendar)
        }
        try validateRegisteredDomains(data: data, url: targetURL, registry: registry)
        return config
    }

    private static func validateTimeouts(_ config: SmithConfig, at url: URL) throws {
        let timeouts = [("hostIdleTimeout", config.hostIdleTimeout),
                        ("messages.writeHostIdleTimeout", config.messages.writeHostIdleTimeout),
                        ("messages.secondaryIdleTimeout", config.messages.secondaryIdleTimeout)]
        for (key, value) in timeouts {
            guard let timeout = value, SmithDurationParser.idleTimeoutSeconds(timeout) == nil else { continue }
            throw SmithError(
                code: "invalid_config",
                message: "Invalid \(key) \"\(timeout)\" in \(url.path).",
                exitCode: .usageError,
                remediation: "Use a duration such as 30s, 15m, 2h or 1d, or \"never\"."
            )
        }
    }

    private static func validateRegisteredDomains(data: Data, url: URL, registry: DomainRegistry) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        for descriptor in registry.allDescriptors() {
            guard let validate = descriptor.validateConfig,
                  let domainObject = root[descriptor.id] else {
                continue
            }
            let domainData = try JSONSerialization.data(
                withJSONObject: domainObject,
                options: [.fragmentsAllowed, .sortedKeys]
            )
            try validate(domainData, url)
        }
    }

    private static func validateCalendar(_ calendar: CobbleCalendarConfig) throws {
        if let rules = calendar.calendars {
            if rules.isEmpty {
                throw invalidField("calendar.calendars", expected: "a non-empty list of Calendar rules")
            }
            for (index, rule) in rules.enumerated() {
                let key = "calendar.calendars[\(index)]"
                try validateCalendarTarget(title: rule.title, source: rule.source, key: key)
                if rule.days?.isEmpty == true {
                    throw invalidField(
                        "\(key).days",
                        expected: "a non-empty list of weekdays (mon through sun)"
                    )
                }
            }
        }
        if let target = calendar.defaultCalendar {
            try validateCalendarTarget(title: target.title, source: target.source, key: "calendar.defaultCalendar")
        }
    }

    private static func validateCalendarTarget(title: String, source: String?, key: String) throws {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw invalidField("\(key).title", expected: "a non-blank Calendar title")
        }
        if source?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            throw invalidField("\(key).source", expected: "a non-blank Calendar Source")
        }
    }

    private static func invalidField(_ key: String, expected: String) -> SmithError {
        SmithError(code: "invalid_config", message: "\(key) must be \(expected).", exitCode: .usageError)
    }
}

/// Parses config idle-timeout strings: `<n>s`, `<n>m`, `<n>h`, `<n>d`, or `"never"`.
public enum SmithDurationParser {
    /// Parsed idle timeout; `seconds` is `nil` for `"never"`.
    public struct IdleTimeout: Sendable, Equatable {
        public let seconds: Int?
    }

    /// Returns `nil` when the value is not a valid duration or `"never"`.
    public static func idleTimeoutSeconds(_ raw: String) -> IdleTimeout? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "never" {
            return IdleTimeout(seconds: nil)
        }
        guard let unit = value.last, let multiplier = unitSeconds[unit],
              value.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }),
              let amount = Int(value.dropLast()) else {
            return nil
        }
        let (product, overflow) = amount.multipliedReportingOverflow(by: multiplier)
        return overflow ? nil : IdleTimeout(seconds: product)
    }

    fileprivate static func seconds(_ raw: String?, fallback: @autoclosure () -> Int?) -> Int? {
        guard let raw, let parsed = idleTimeoutSeconds(raw) else { return fallback() }
        return parsed.seconds
    }

    private static let unitSeconds: [Character: Int] = ["s": 1, "m": 60, "h": 3600, "d": 86_400]
}

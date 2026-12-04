import Foundation
import SmithCore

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

    /// Fails closed on a malformed `calendar` section, an empty rule list, or a blank title or Calendar Source.
    static func validate(rawData: Data, url: URL) throws {
        let calendar: CobbleCalendarConfig
        do {
            calendar = try JSONDecoder().decode(CobbleCalendarConfig.self, from: rawData)
        } catch {
            throw SmithError(
                code: "invalid_config",
                message: "Malformed calendar configuration at \(url.path): \(error.localizedDescription)",
                exitCode: .usageError,
                remediation: "Fix the calendar section in \(url.path) or remove it to use defaults."
            )
        }
        if let rules = calendar.calendars {
            if rules.isEmpty {
                throw invalidField("calendar.calendars", expected: "a non-empty list of Calendar rules")
            }
            for (index, rule) in rules.enumerated() {
                let key = "calendar.calendars[\(index)]"
                try validateTarget(title: rule.title, source: rule.source, key: key)
                if rule.days?.isEmpty == true {
                    throw invalidField("\(key).days", expected: "a non-empty list of weekdays (mon through sun)")
                }
            }
        }
        if let target = calendar.defaultCalendar {
            try validateTarget(title: target.title, source: target.source, key: "calendar.defaultCalendar")
        }
    }

    private static func validateTarget(title: String, source: String?, key: String) throws {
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

public extension SmithConfig {
    /// Calendar selection rules and default target from the `calendar` section of the config file.
    var calendar: CobbleCalendarConfig? {
        domainConfig(CobbleCalendarConfig.self, for: CobbleCalendarDomain.descriptor.id)
    }
}

import Foundation

/// Parses `--since`, `--before`, and `--context-since` values into absolute instants.
public enum SmithTimeParser {
    private static let relativeUnits: [Character: TimeInterval] = [
        "m": 60, "h": 3600, "d": 86_400, "w": 604_800
    ]

    /// Accepts `20m`, `12h`, `3d`, `2w`, `today`, `yesterday`, `YYYY-MM-DD`, and ISO-8601
    /// timestamps; naive dates and timestamps are read in `calendar`'s time zone.
    public static func parse(
        _ raw: String,
        now: Date,
        calendar: Calendar = .current
    ) throws -> Date {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = value.lowercased()
        if lowered == "today" {
            return calendar.startOfDay(for: now)
        }
        if lowered == "yesterday" {
            let startOfToday = calendar.startOfDay(for: now)
            if let start = calendar.date(byAdding: .day, value: -1, to: startOfToday) {
                return start
            }
        }
        if let unit = lowered.last, let seconds = relativeUnits[unit],
           let amount = Int(lowered.dropLast()), amount >= 0 {
            return now.addingTimeInterval(-Double(amount) * seconds)
        }
        if let date = absoluteDate(value, calendar: calendar) {
            return date
        }
        throw SmithError(
            code: "usage_error",
            message: "Invalid time value \"\(raw)\".",
            exitCode: .usageError,
            hint: "Use 20m, 12h, 3d, 2w, today, yesterday, YYYY-MM-DD, or an ISO-8601 timestamp."
        )
    }

    /// A calendar day includes every instant up to the start of the following local day.
    public static func parseUpperBound(
        _ raw: String,
        now: Date,
        calendar: Calendar = .current
    ) throws -> Date {
        let date = try parse(raw, now: now, calendar: calendar)
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "today" || value == "yesterday" || value.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil {
            return calendar.dateInterval(of: .day, for: date)?.end ?? date
        }
        return date
    }

    private static func absoluteDate(_ value: String, calendar: Calendar) -> Date? {
        let isoOptions: [ISO8601DateFormatter.Options] = [
            .withInternetDateTime,
            [.withInternetDateTime, .withFractionalSeconds]
        ]
        for options in isoOptions {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            if let date = formatter.date(from: value) {
                return date
            }
        }
        for pattern in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.isLenient = false
            formatter.dateFormat = pattern
            if let date = formatter.date(from: value) {
                return date
            }
        }
        return nil
    }
}

import Foundation
import SmithCore

struct CalendarReadWindow {
    let start: Date
    let end: Date
    var includesEnd = false

    var queryEnd: Date {
        // EventKit predicates can exclude their upper endpoint. Apply the exact bound after fetching.
        includesEnd ? end.addingTimeInterval(1) : end
    }

    func contains(_ event: CalendarEventRecord) -> Bool {
        let overlapsStart = event.endDate > start || event.startDate == start
        return overlapsStart && (event.startDate < end || (includesEnd && event.startDate == end))
    }

    func matches(_ weekdays: [CalendarWeekday], in calendar: Calendar) -> Bool {
        let allowed = Set(weekdays.map(\.calendarWeekdayNumber))
        let firstDay = calendar.startOfDay(for: start)
        for offset in 0..<7 {
            guard let shifted = calendar.date(byAdding: .day, value: offset, to: firstDay) else { return false }
            let day = calendar.startOfDay(for: shifted)
            guard day < end || (includesEnd && day == end) else { return false }
            if allowed.contains(calendar.component(.weekday, from: day)) {
                return true
            }
        }
        return false
    }

    func metadata(in timeZone: TimeZone) -> CalendarWindowMeta {
        CalendarWindowMeta(from: Self.timestamp(start, in: timeZone), to: Self.timestamp(end, in: timeZone))
    }

    static func explicit(start: Date, end: Date, includesEnd: Bool) throws -> Self {
        guard start < end || (includesEnd && start == end) else {
            throw usageError("--from must be on or before --to.")
        }
        return Self(start: start, end: end, includesEnd: includesEnd)
    }

    static func parse(_ value: String, in calendar: Calendar) throws -> (date: Date, isLocalDay: Bool) {
        let day = String(value.prefix(10))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = value == day ? calendar.timeZone : .gmt
        formatter.dateFormat = "yyyy-MM-dd"
        // A local day may begin after midnight. The round trip still rejects invalid or skipped dates.
        formatter.isLenient = true
        guard let date = formatter.date(from: day), formatter.string(from: date) == day else {
            throw dateUsageError()
        }
        if value == day {
            return (calendar.startOfDay(for: date), true)
        }

        let pattern = #/
            [0-9]{4}-[0-9]{2}-[0-9]{2}T(?:[01][0-9]|2[0-3]):[0-5][0-9]
            (?::[0-5][0-9](?:\.[0-9]+)?)?(?:Z|[+-](?:[01][0-9]|2[0-3]):?[0-5][0-9])
            /#
        guard value.wholeMatch(of: pattern) != nil else {
            throw dateUsageError()
        }
        let timestamp = Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains("."))
        // Foundation expects seconds in its internet date format.
        let normalized = value.dropFirst(16).first == ":"
            ? value : String(value.prefix(16)) + ":00" + value.dropFirst(16)
        guard let parsed = try? timestamp.parse(normalized) else { throw dateUsageError() }
        return (parsed, false)
    }

    /// A `list` bound: everything `parse` takes, plus `today`, `tomorrow`, `now`, and signed `d`, `h`, or `m` offsets.
    /// Day words and day offsets cover whole local days; `now`, hour, and minute offsets are instants.
    static func parseBound(_ value: String, now: Date, in calendar: Calendar) throws -> (date: Date, isLocalDay: Bool) {
        func day(_ offset: Int) throws -> (date: Date, isLocalDay: Bool) {
            let today = calendar.startOfDay(for: now)
            guard let shifted = calendar.date(byAdding: .day, value: offset, to: today) else { throw dateUsageError() }
            return (calendar.startOfDay(for: shifted), true)
        }

        switch value.lowercased() {
        case "today": return try day(0)
        case "tomorrow": return try day(1)
        case "now": return (now, false)
        default: break
        }
        guard let match = value.wholeMatch(of: #/([+-])([0-9]{1,6})([dhm])/#), let magnitude = Int(match.2) else {
            return try parse(value, in: calendar)
        }
        let amount = match.1 == "-" ? -magnitude : magnitude
        if match.3 == "d" { return try day(amount) }
        return (now.addingTimeInterval(Double(amount) * (match.3 == "h" ? 3_600 : 60)), false)
    }

    static func timestamp(_ date: Date, in timeZone: TimeZone = .gmt) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        if date.timeIntervalSinceReferenceDate.rounded() != date.timeIntervalSinceReferenceDate {
            formatter.formatOptions.insert(.withFractionalSeconds)
        }
        return formatter.string(from: date)
    }

    private static func dateUsageError() -> SmithError {
        usageError(
            "Use YYYY-MM-DD or an ISO-8601 timestamp with a time zone for Calendar dates. "
                + "`calendar list` also takes today, tomorrow, now, and offsets such as +7d or -2h."
        )
    }
}

func usageError(_ message: String) -> SmithError {
    SmithError(code: "usage_error", message: message, exitCode: .usageError)
}

extension CalendarsAccessStatus {
    func requireFullAccess() throws {
        guard self == .granted else {
            throw SmithError(
                code: "calendars_permission_required",
                message: "Calendars full access is required to access Events.",
                exitCode: .permissionOrGuardBlocked,
                missingPermission: "calendars",
                status: rawValue,
                remediation: "Run cobble authorize in an interactive terminal to set up Calendars Full Access."
            )
        }
    }
}

import Foundation
import SmithCore

/// Deterministic date and time parser for Reminders write commands: exact dates, `today`/`tomorrow`, and `+N`
/// offsets.
public enum RemindersDateParser {
    static let gregorian: Calendar = Calendar(identifier: .gregorian)

    public static func parse(
        _ raw: String,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) throws -> ParsedReminderDate {
        var calendar = gregorian
        calendar.timeZone = timeZone
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let parsed = try relativeDay(input, now: now, calendar: calendar)
            ?? offset(input, now: now, calendar: calendar)
            ?? localDate(input, calendar: calendar)
            ?? isoInstant(raw.trimmingCharacters(in: .whitespacesAndNewlines), calendar: calendar) {
            return parsed
        }
        throw invalidDate(raw)
    }

    static func invalidDate(_ raw: String) -> SmithError {
        SmithError(
            code: "invalid_date",
            message: "Could not read '\(raw)' as an exact date or time.",
            exitCode: .usageError,
            hint: "Use an exact value such as 2026-12-05, 2026-12-05 09:30, tomorrow 09:00, +2d, or +3h."
        )
    }

    /// `today`, `tomorrow`, `today HH:mm`, `tomorrow HH:mm`.
    private static func relativeDay(_ input: String, now: Date, calendar: Calendar) throws -> ParsedReminderDate? {
        let parts = input.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let word = parts.first, ["today", "tomorrow"].contains(word), parts.count <= 2 else { return nil }
        let start = calendar.startOfDay(for: now)
        guard let day = calendar.date(byAdding: .day, value: word == "today" ? 0 : 1, to: start) else { return nil }
        guard parts.count == 2 else { return allDay(day, calendar: calendar) }
        guard let time = clock(parts[1]) else { throw invalidDate(input) }
        var wall = calendar.dateComponents([.year, .month, .day], from: day)
        (wall.hour, wall.minute, wall.second) = (time.hour, time.minute, time.second)
        return try timed(wall, calendar: calendar, raw: input)
    }

    /// `+Nd`, `+Nw` (all-day) and `+Nm`, `+Nh` (timed).
    private static func offset(_ input: String, now: Date, calendar: Calendar) throws -> ParsedReminderDate? {
        guard input.hasPrefix("+"), let unit = input.last else { return nil }
        guard let amount = Int(input.dropFirst().dropLast()), (1...100_000).contains(amount) else {
            throw invalidDate(input)
        }
        switch unit {
        case "d", "w":
            let days = unit == "w" ? amount * 7 : amount
            guard let day = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now)) else {
                throw invalidDate(input)
            }
            return allDay(day, calendar: calendar)
        case "m", "h":
            let seconds = TimeInterval(amount) * (unit == "h" ? 3_600 : 60)
            let target = now.addingTimeInterval(seconds)
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: target)
            return try timed(parts, calendar: calendar, raw: input)
        default:
            throw invalidDate(input)
        }
    }

    /// `YYYY-MM-DD`, `YYYY-MM-DD HH:mm[:ss]`, `YYYY-MM-DDTHH:mm[:ss]` in the local time zone.
    private static func localDate(_ input: String, calendar: Calendar) throws -> ParsedReminderDate? {
        let pieces = input.split(omittingEmptySubsequences: false) { $0 == " " || $0 == "t" }.map(String.init)
        guard (1...2).contains(pieces.count), let ymd = yearMonthDay(pieces[0]) else { return nil }
        if pieces.count == 1 {
            guard let date = validDate(ymd, hour: 0, minute: 0, second: 0, calendar: calendar) else {
                throw invalidDate(input)
            }
            return allDay(date, calendar: calendar)
        }
        guard let time = clock(pieces[1]) else { return nil }
        let wall = DateComponents(
            year: ymd[0], month: ymd[1], day: ymd[2],
            hour: time.hour, minute: time.minute, second: time.second
        )
        return try timed(wall, calendar: calendar, raw: input)
    }

    /// ISO-8601 timestamps carrying `Z` or an explicit offset.
    private static func isoInstant(_ input: String, calendar: Calendar) throws -> ParsedReminderDate? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var date = formatter.date(from: input)
        if date == nil {
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            date = formatter.date(from: input)
        }
        guard let date else { return nil }
        return timedInstant(date, calendar: calendar)
    }

    private static func yearMonthDay(_ text: String) -> [Int]? {
        let fields = text.split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0].count == 4, fields[1].count == 2, fields[2].count == 2,
              fields.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }) else { return nil }
        return fields.compactMap { Int($0) }
    }

    private static func clock(_ text: String) -> DateComponents? {
        let fields = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(fields.count), fields.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isNumber) }),
              let hour = Int(fields[0]), let minute = Int(fields[1]), (0...23).contains(hour),
              (0...59).contains(minute) else { return nil }
        let second = fields.count == 3 ? Int(fields[2]) : 0
        guard let second, (0...59).contains(second) else { return nil }
        return DateComponents(hour: hour, minute: minute, second: second)
    }

    private static func validDate(
        _ ymd: [Int], hour: Int, minute: Int, second: Int, calendar: Calendar
    ) -> Date? {
        let wanted = DateComponents(
            year: ymd[0], month: ymd[1], day: ymd[2], hour: hour, minute: minute, second: second
        )
        guard let date = calendar.date(from: wanted) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard back.year == ymd[0], back.month == ymd[1], back.day == ymd[2], back.hour == hour,
              back.minute == minute, back.second == second else { return nil }
        return date
    }

    private static func allDay(_ date: Date, calendar: Calendar) -> ParsedReminderDate {
        let ymd = calendar.dateComponents([.year, .month, .day], from: date)
        var components = DateComponents()
        components.calendar = gregorian
        components.year = ymd.year
        components.month = ymd.month
        components.day = ymd.day
        return ParsedReminderDate(
            date: calendar.startOfDay(for: date), components: components, isAllDay: true,
            formatted: String(format: "%04d-%02d-%02d", ymd.year ?? 0, ymd.month ?? 0, ymd.day ?? 0),
            weekday: weekdayName(date, calendar: calendar)
        )
    }

    private static func timed(_ wall: DateComponents, calendar: Calendar, raw: String) throws -> ParsedReminderDate {
        let second = wall.second ?? 0
        guard let year = wall.year, let month = wall.month, let day = wall.day, let hour = wall.hour,
              let minute = wall.minute,
              let date = validDate([year, month, day], hour: hour, minute: minute, second: second, calendar: calendar)
        else {
            throw invalidDate(raw)
        }
        return timedInstant(date, calendar: calendar)
    }

    private static func timedInstant(_ date: Date, calendar: Calendar) -> ParsedReminderDate {
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        if components.second == 0 { components.second = nil }
        components.calendar = gregorian
        components.timeZone = calendar.timeZone
        // EventKit rebuilds the instant from these components. Disambiguate the second occurrence only.
        let offset = calendar.timeZone.secondsFromGMT(for: date)
        if let rebuilt = components.date, calendar.timeZone.secondsFromGMT(for: rebuilt) != offset {
            components.timeZone = TimeZone(secondsFromGMT: offset)
        }
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = calendar.timeZone
        formatter.formatOptions = [.withInternetDateTime]
        return ParsedReminderDate(
            date: date, components: components, isAllDay: false,
            formatted: formatter.string(from: date), weekday: weekdayName(date, calendar: calendar)
        )
    }

    static func weekdayName(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = gregorian
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEEE"
        return formatter.string(from: date)
    }
}

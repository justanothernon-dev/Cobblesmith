import Foundation
import SmithCore

/// Ordinal recurrence parser and validator for Reminders write commands.
///
/// `<daily|weekly|monthly|yearly> [xN | every N | interval N] [days]` where days is a comma list of weekdays
/// (`mon,wed`), ordinal weekdays (`last-fri`, `2nd-mon`, stored as `-1:fri` / `2:mon`), or month days (`1,15`).
public enum RecurrenceBuilder {
    static let weekdays = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
    private static let frequencies = ["daily", "weekly", "monthly", "yearly"]

    public static func parse(
        _ expression: String,
        until: String? = nil,
        count: Int? = nil,
        timeZone: TimeZone = .current
    ) throws -> ReminderRecurrenceRecord {
        var tokens = expression.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard let frequency = tokens.first, frequencies.contains(frequency) else {
            throw invalid(expression, "Start with daily, weekly, monthly, or yearly.")
        }
        tokens.removeFirst()
        let interval = try takeInterval(&tokens, expression: expression)
        var weekdayList: [String] = []
        var monthDays: [Int] = []
        for token in tokens {
            for item in token.split(separator: ",").map(String.init) {
                if let day = Int(item) {
                    monthDays.append(day)
                } else {
                    weekdayList.append(try weekdayToken(item, frequency: frequency, expression: expression))
                }
            }
        }
        try validate(frequency: frequency, monthDays: monthDays, expression: expression)
        let end = try endDate(until, count: count, timeZone: timeZone)
        return ReminderRecurrenceRecord(
            frequency: frequency, interval: interval, daysOfWeek: weekdayList, daysOfMonth: monthDays,
            count: count, endDate: end
        )
    }

    private static func takeInterval(_ tokens: inout [String], expression: String) throws -> Int {
        guard let first = tokens.first else { return 1 }
        var raw: String?
        if first.hasPrefix("x"), first.count > 1 {
            raw = String(first.dropFirst())
            tokens.removeFirst()
        } else if first == "every" || first == "interval" {
            tokens.removeFirst()
            raw = tokens.isEmpty ? "" : tokens.removeFirst()
        }
        guard let raw else { return 1 }
        guard let value = Int(raw), (1...999).contains(value) else {
            throw invalid(expression, "Intervals are whole numbers from 1 to 999, as in weekly x2.")
        }
        return value
    }

    /// Returns `fri` for a plain weekday or `-1:fri` / `2:mon` for an ordinal weekday.
    private static func weekdayToken(_ item: String, frequency: String, expression: String) throws -> String {
        let parts = item.split(separator: "-", maxSplits: 1).map(String.init)
        guard let dayName = parts.last.map({ String($0.prefix(3)) }), weekdays.contains(dayName),
              parts.last.map({ isWeekdayWord($0) }) == true else {
            throw invalid(expression, "Unknown day '\(item)'. Use mon..sun, 2nd-mon, or last-fri.")
        }
        guard parts.count == 2 else {
            guard frequency != "daily" else {
                throw invalid(expression, "Weekdays like \(item) need weekly, monthly, or yearly repeats.")
            }
            return dayName
        }
        guard let position = ordinal(parts[0]) else {
            throw invalid(expression, "Unknown position '\(parts[0])'. Use 1st..5th or last.")
        }
        let bound = frequency == "monthly" ? 5 : (frequency == "yearly" ? 53 : 0)
        guard bound > 0, abs(position) <= bound else {
            throw invalid(expression, "Positions like \(item) need monthly or yearly repeats.")
        }
        return "\(position):\(dayName)"
    }

    private static func isWeekdayWord(_ word: String) -> Bool {
        let full = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        return word.count == 3 || full.contains(word) || ["tues", "thur", "thurs"].contains(word)
    }

    private static func ordinal(_ text: String) -> Int? {
        if text == "last" { return -1 }
        let digits = text.prefix { $0.isNumber }
        let suffix = text.dropFirst(digits.count)
        guard let value = Int(digits), value > 0, ["", "st", "nd", "rd", "th"].contains(String(suffix)) else {
            return nil
        }
        return value
    }

    private static func validate(frequency: String, monthDays: [Int], expression: String) throws {
        guard !monthDays.isEmpty else { return }
        guard frequency == "monthly" else {
            throw invalid(expression, "Month days such as 1,15 need a monthly repeat.")
        }
        guard monthDays.allSatisfy({ $0 != 0 && (-31...31).contains($0) }) else {
            throw invalid(expression, "Month days run from 1 to 31 (or -1 for the last day).")
        }
    }

    private static func endDate(_ until: String?, count: Int?, timeZone: TimeZone) throws -> String? {
        if let count, count <= 0 {
            throw SmithError(code: "invalid_recurrence", message: "Repeat count must be at least 1.",
                              exitCode: .usageError)
        }
        guard let until else { return nil }
        guard count == nil else {
            throw SmithError(code: "invalid_recurrence", message: "Use either a repeat end date or a count, not both.",
                              exitCode: .usageError)
        }
        let parsed = try RemindersDateParser.parse(until, timeZone: timeZone)
        guard parsed.isAllDay, until.count == 10 else {
            throw SmithError(code: "invalid_recurrence", message: "Repeat end dates use YYYY-MM-DD.",
                              exitCode: .usageError, hint: "For example --repeat-until 2027-06-01.")
        }
        return parsed.formatted
    }

    private static func invalid(_ expression: String, _ hint: String) -> SmithError {
        SmithError(
            code: "invalid_recurrence",
            message: "Could not read repeat rule '\(expression)'.",
            exitCode: .usageError,
            hint: "\(hint) Examples: daily, weekly x2 tue,thu, monthly 1,15, monthly last-fri."
        )
    }
}

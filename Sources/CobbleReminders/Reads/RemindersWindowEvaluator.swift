import Foundation
import SmithCore

struct RemindersWindowEvaluator {
    enum Request {
        case days(kind: String, offset: Int, count: Int)
        case overdue(beforeTodayOnly: Bool)
        case now
        case due(from: String, end: String)
    }

    let bounds: RemindersWindowBounds
    private let start: Date?
    private let end: Date
    private let allDayEnd: Date
    private let dates: RemindersReadDates
    private let openOnly: Bool

    init(_ request: Request, now: Date, dates: RemindersReadDates) throws {
        self.dates = dates
        let calendar = dates.calendar
        let today = calendar.startOfDay(for: now)
        let kind: String
        switch request {
        case let .days(name, offset, count):
            guard count > 0,
                  let first = calendar.date(byAdding: .day, value: offset, to: today),
                  let last = calendar.date(byAdding: .day, value: count, to: first), last > first else {
                throw Self.invalidWindow("Specify a positive number of days within the supported date range.")
            }
            (kind, start, end, allDayEnd, openOnly) = (name, first, last, last, false)
        case let .overdue(beforeTodayOnly):
            (kind, start, end, allDayEnd, openOnly) = ("overdue", nil, beforeTodayOnly ? today : now, today, true)
        case .now:
            guard let nextHour = calendar.dateInterval(of: .hour, for: now)?.end else {
                throw Self.invalidWindow("Could not determine the next hour.")
            }
            (kind, start, end, allDayEnd, openOnly) = ("now", nil, nextHour, today, true)
        case let .due(from, endBound):
            guard let first = dates.parseBound(from, end: false), let last = dates.parseBound(endBound, end: true),
                  first < last else {
                throw Self.invalidWindow("Specify an increasing due window using dates or ISO 8601 timestamps.")
            }
            (kind, start, end, allDayEnd, openOnly) = ("due", first, last, last, false)
        }
        bounds = RemindersWindowBounds(kind: kind, start: start.map(RemindersReadDates.timestamp),
                                       end: RemindersReadDates.timestamp(end))
    }

    func matchingDate(_ record: ReminderRecord) -> Date? {
        guard let date = record.dueDate.flatMap(dates.parse),
              contains(date, allDay: record.allDay == true, completed: record.completed == true) else { return nil }
        return date
    }

    func contains(_ date: Date, allDay: Bool, completed: Bool) -> Bool {
        !(openOnly && completed) && (start.map { date >= $0 } ?? true) && date < (allDay ? allDayEnd : end)
    }

    private static func invalidWindow(_ message: String) -> SmithError {
        SmithError(code: "invalid_window", message: message, exitCode: .usageError)
    }
}

struct RemindersReadDates {
    let timeZone: TimeZone
    private static let utc = TimeZone(secondsFromGMT: 0) ?? .gmt

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private func dayStyle(_ zone: TimeZone) -> Date.ISO8601FormatStyle {
        Date.ISO8601FormatStyle(timeZone: zone).year().month().day().dateSeparator(.dash)
    }

    static func timestamp(_ date: Date) -> String {
        let hasFraction = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) != 0
        return date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: hasFraction))
    }

    static func coreDataDate(_ raw: Double?) -> Date? {
        guard let raw, raw.isFinite else { return nil }
        return Date(timeIntervalSinceReferenceDate: raw)
    }

    func display(_ raw: Double?, allDay: Bool = false) -> String? {
        guard let raw, let date = Self.coreDataDate(raw) else { return nil }
        guard allDay else { return Self.timestamp(date) }
        let zone = raw.truncatingRemainder(dividingBy: 86_400) == 0 ? Self.utc : timeZone
        return dayStyle(zone).format(date)
    }

    func allDayDate(_ raw: Double) -> Date? {
        guard let instant = Self.coreDataDate(raw) else { return nil }
        guard raw.truncatingRemainder(dividingBy: 86_400) == 0 else { return calendar.startOfDay(for: instant) }
        var utc = calendar
        utc.timeZone = Self.utc
        return calendar.date(from: utc.dateComponents([.year, .month, .day], from: instant))
    }

    func floatingDate(_ raw: Double) -> Date? {
        guard let instant = Self.coreDataDate(raw) else { return nil }
        var utc = calendar
        utc.timeZone = Self.utc
        let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second, .nanosecond]
        return calendar.date(from: utc.dateComponents(fields, from: instant))
    }

    func day(_ date: Date) -> String {
        dayStyle(timeZone).format(date)
    }

    func parse(_ value: String) -> Date? {
        let style = dayStyle(timeZone)
        if value.count == 10, let date = try? style.parse(value), style.format(date) == value {
            return calendar.startOfDay(for: date)
        }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    func parseBound(_ input: String, end: Bool) -> Date? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let date = parse(value) else { return nil }
        return end && value.count == 10 ? calendar.date(byAdding: .day, value: 1, to: date) : date
    }
}

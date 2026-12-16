import Foundation
import SmithCore

struct RemindersWindowEvaluator {
    enum Request {
        case days(kind: String, offset: Int, count: Int, includeCreatedToday: Bool = false)
        case hours(Int)
        case overdue
        case now
        case range(from: String, end: String)
    }

    struct Candidate {
        let dueDate: Date?
        let startDate: Date?
        let creationDate: Date?
        let earlyReminders: [ReminderEarlyAlertRecord]
        let allDay: Bool
        let completed: Bool
    }

    let bounds: RemindersWindowBounds
    let includeCreatedToday: Bool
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
        case let .days(name, offset, count, createdToday):
            guard count > 0,
                  let first = calendar.date(byAdding: .day, value: offset, to: today),
                  let last = calendar.date(byAdding: .day, value: count, to: first), last > first else {
                throw Self.invalidWindow("Specify a positive number of days within the supported date range.")
            }
            (kind, start, end, allDayEnd, openOnly, includeCreatedToday) = (
                name, first, last, last, false, name == "today" && createdToday
            )
        case let .hours(count):
            guard let last = calendar.date(byAdding: .hour, value: count, to: now), last > now else {
                throw Self.invalidWindow("Specify a positive number of hours within the supported date range.")
            }
            (kind, start, end, allDayEnd, openOnly, includeCreatedToday) = ("\(count)h", now, last, last, false, false)
        case .overdue:
            (kind, start, end, allDayEnd, openOnly, includeCreatedToday) = ("overdue", nil, now, today, true, false)
        case .now:
            guard let nextHour = calendar.dateInterval(of: .hour, for: now)?.end else {
                throw Self.invalidWindow("Could not determine the next hour.")
            }
            (kind, start, end, allDayEnd, openOnly, includeCreatedToday) = (
                "now", nil, nextHour, today, true, false
            )
        case let .range(from, endBound):
            guard let first = dates.parseBound(from, end: false), let last = dates.parseBound(endBound, end: true),
                  first < last else {
                throw Self.invalidWindow("Specify an increasing --from/--to window using dates or ISO 8601 timestamps.")
            }
            (kind, start, end, allDayEnd, openOnly, includeCreatedToday) = (
                "range", first, last, last, false, false
            )
        }
        bounds = RemindersWindowBounds(kind: kind, start: start.map(RemindersReadDates.timestamp),
                                       end: RemindersReadDates.timestamp(end))
    }

    func matchingDate(_ record: ReminderRecord) -> Date? {
        matchingDate(Candidate(
            dueDate: record.dueDate.flatMap(dates.parse),
            startDate: record.startDate.flatMap(dates.parse),
            creationDate: record.creationDate.flatMap(dates.parse),
            earlyReminders: record.earlyReminders ?? [],
            allDay: record.allDay == true,
            completed: record.completed == true
        ))
    }

    func matchingDate(_ candidate: Candidate) -> Date? {
        if let dueDate = candidate.dueDate,
           contains(dueDate, allDay: candidate.allDay, completed: candidate.completed) {
            return dueDate
        }
        guard let start, !candidate.completed else { return nil }
        if let startDate = candidate.startDate, startDate < end,
           candidate.dueDate.map({ $0 >= start }) ?? true {
            return startDate
        }
        if let dueDate = candidate.dueDate, dueDate >= start {
            let calendar = dates.calendar
            if let fireDate = candidate.earlyReminders
                .compactMap({ $0.fireDate(relativeTo: dueDate, calendar: calendar) })
                .filter({ $0 < end })
                .min() {
                return fireDate
            }
        }
        if includeCreatedToday, candidate.dueDate == nil,
           let creationDate = candidate.creationDate,
           creationDate >= start, creationDate < end {
            return creationDate
        }
        return nil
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

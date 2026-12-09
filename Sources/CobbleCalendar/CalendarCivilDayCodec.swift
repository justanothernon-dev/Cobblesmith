import Foundation

/// The one conversion between the three ways an all-day end is written: the inclusive CLI date, the exclusive
/// next midnight every `CalendarEventRecord` carries, and EventKit's inclusive `23:59:59`.
enum CalendarCivilDayCodec {
    /// The midnight that follows the last day of an inclusive local date.
    static func exclusiveEnd(fromInclusiveLocalDate date: Date, calendar: Calendar) -> Date {
        let day = calendar.startOfDay(for: date)
        // A local day is not always 24 hours long, so step by calendar day and snap back to its start.
        let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        return calendar.startOfDay(for: next)
    }

    /// EventKit reads back `23:59:59` of the last day. An end already at a later midnight is kept.
    static func exclusiveEnd(fromEventKitEnd end: Date, start: Date, calendar: Calendar) -> Date {
        if end > start, calendar.startOfDay(for: end) == end { return end }
        return exclusiveEnd(fromInclusiveLocalDate: end, calendar: calendar)
    }

    /// EventKit all-day `endDate` is inclusive.
    static func eventKitEnd(fromExclusiveEnd end: Date) -> Date {
        end.addingTimeInterval(-1)
    }
}

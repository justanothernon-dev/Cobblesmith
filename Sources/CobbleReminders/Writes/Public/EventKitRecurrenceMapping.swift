// Adapted from RemCTL, MIT License.
// Copyright (c) 2026 RemCTL contributors
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software, subject to the
// conditions of the MIT License: the above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.

import EventKit
import Foundation

extension EventKitReminderMapping {
    /// Builds an `EKRecurrenceRule` from a validated record; ordinal weekdays (`-1:fri`) become week numbers.
    static func recurrenceRule(from record: ReminderRecurrenceRecord) -> EKRecurrenceRule? {
        let frequency: EKRecurrenceFrequency
        switch record.frequency {
        case "daily": frequency = .daily
        case "weekly": frequency = .weekly
        case "monthly": frequency = .monthly
        case "yearly": frequency = .yearly
        default: return nil
        }
        let rawDays = record.daysOfWeek ?? []
        let days = rawDays.compactMap(dayOfWeek)
        guard days.count == rawDays.count else { return nil }
        var end: EKRecurrenceEnd?
        if let count = record.count {
            end = EKRecurrenceEnd(occurrenceCount: count)
        } else if let endDate = record.endDate,
                  let parsed = try? RemindersDateParser.parse(endDate + " 23:59") {
            end = EKRecurrenceEnd(end: parsed.date)
        }
        let monthDays = record.daysOfMonth ?? []
        let months = record.monthsOfYear ?? []
        let positions = record.setPositions ?? []
        return EKRecurrenceRule(
            recurrenceWith: frequency, interval: record.interval,
            daysOfTheWeek: days.isEmpty ? nil : days,
            daysOfTheMonth: monthDays.isEmpty ? nil : monthDays.map { NSNumber(value: $0) },
            monthsOfTheYear: months.isEmpty ? nil : months.map { NSNumber(value: $0) },
            weeksOfTheYear: nil, daysOfTheYear: nil,
            setPositions: positions.isEmpty ? nil : positions.map { NSNumber(value: $0) },
            end: end
        )
    }

    static func recurrenceRecord(_ rule: EKRecurrenceRule) -> ReminderRecurrenceRecord {
        let frequency: String
        switch rule.frequency {
        case .daily: frequency = "daily"
        case .weekly: frequency = "weekly"
        case .monthly: frequency = "monthly"
        case .yearly: frequency = "yearly"
        @unknown default: frequency = "unknown"
        }
        let days = (rule.daysOfTheWeek ?? []).map { day -> String in
            let name = RecurrenceBuilder.weekdays[max(0, min(6, day.dayOfTheWeek.rawValue - 1))]
            return day.weekNumber == 0 ? name : "\(day.weekNumber):\(name)"
        }
        return ReminderRecurrenceRecord(
            frequency: frequency, interval: rule.interval, daysOfWeek: days,
            daysOfMonth: (rule.daysOfTheMonth ?? []).map(\.intValue),
            monthsOfYear: (rule.monthsOfTheYear ?? []).map(\.intValue),
            setPositions: (rule.setPositions ?? []).map(\.intValue),
            count: rule.recurrenceEnd.flatMap { $0.occurrenceCount > 0 ? $0.occurrenceCount : nil },
            endDate: rule.recurrenceEnd?.endDate.map { String(iso($0).prefix(10)) }
        )
    }

    private static func dayOfWeek(_ token: String) -> EKRecurrenceDayOfWeek? {
        let parts = token.split(separator: ":").map(String.init)
        guard let name = parts.last, let index = RecurrenceBuilder.weekdays.firstIndex(of: name),
              let weekday = EKWeekday(rawValue: index + 1) else { return nil }
        guard parts.count == 2 else { return EKRecurrenceDayOfWeek(weekday) }
        guard let number = Int(parts[0]), number != 0, (-53...53).contains(number) else { return nil }
        return EKRecurrenceDayOfWeek(dayOfTheWeek: weekday, weekNumber: number)
    }
}

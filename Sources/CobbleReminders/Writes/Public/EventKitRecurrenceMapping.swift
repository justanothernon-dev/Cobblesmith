// Adapted from RemCTL, MIT License.
// Copyright (c) 2026 RemCTL contributors
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software, subject to the
// conditions of the MIT License: the above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.

import EventKit
import Foundation

extension EventKitReminderMapping {
    /// Builds an `EKRecurrenceRule` from a validated record; ordinal weekdays (`-1FR`) become week numbers.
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
        let days = rawDays.compactMap { RecurrenceWeekday(token: $0)?.eventKitDay(in: record.frequency) }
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
        return ReminderRecurrenceRecord(
            frequency: frequency, interval: rule.interval, daysOfWeek: RecurrenceWeekday.tokens(from: rule),
            daysOfMonth: (rule.daysOfTheMonth ?? []).map(\.intValue),
            monthsOfYear: (rule.monthsOfTheYear ?? []).map(\.intValue),
            setPositions: (rule.setPositions ?? []).map(\.intValue),
            count: rule.recurrenceEnd.flatMap { $0.occurrenceCount > 0 ? $0.occurrenceCount : nil },
            endDate: rule.recurrenceEnd?.endDate.map { String(iso($0).prefix(10)) }
        )
    }
}

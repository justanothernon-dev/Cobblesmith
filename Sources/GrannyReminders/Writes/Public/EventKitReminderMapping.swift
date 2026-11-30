// Adapted from RemCTL, MIT License.
// Copyright (c) 2026 RemCTL contributors
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software, subject to the
// conditions of the MIT License: the above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.

import CoreGraphics
import CoreLocation
import EventKit
import Foundation
import GrannyCore

/// Conversions between EventKit reminder objects and GrannyReminders records.
enum EventKitReminderMapping {
    static func record(from reminder: EKReminder) -> ReminderRecord {
        let calendar = reminder.calendar
        let id = RemindersIdentifier.normalizeUUID(reminder.calendarItemExternalIdentifier)
            ?? RemindersIdentifier.normalizeUUID(reminder.calendarItemIdentifier)
            ?? reminder.calendarItemIdentifier
        let listId = calendar.map {
            RemindersIdentifier.normalizeUUID($0.calendarIdentifier) ?? $0.calendarIdentifier
        } ?? ""
        return ReminderRecord(
            id: id, title: reminder.title ?? "", listId: listId,
            listTitle: calendar?.title ?? "", account: calendar?.source?.title,
            completed: reminder.isCompleted, completionDate: reminder.completionDate.map(iso),
            dueDate: format(reminder.dueDateComponents), startDate: format(reminder.startDateComponents),
            allDay: reminder.dueDateComponents.map { $0.hour == nil } ?? false,
            priority: priorityName(reminder.priority), notes: reminder.notes, url: reminder.url?.absoluteString,
            alarms: (reminder.alarms ?? []).map(alarmRecord),
            recurrence: reminder.recurrenceRules?.first.map(recurrenceRecord),
            deepLink: RemindersIdentifier.reminderDeepLink(for: id)
        )
    }

    static func listRecord(from calendar: EKCalendar, openCount: Int, completedCount: Int = 0) -> ReminderListRecord {
        let id = RemindersIdentifier.normalizeUUID(calendar.calendarIdentifier) ?? calendar.calendarIdentifier
        let accountId = calendar.source.map {
            RemindersIdentifier.normalizeUUID($0.sourceIdentifier) ?? $0.sourceIdentifier
        }
        return ReminderListRecord(
            id: id, title: calendar.title, account: calendar.source?.title,
            accountId: accountId, color: colorHex(calendar.cgColor),
            openCount: openCount, completedCount: completedCount
        )
    }

    // MARK: Dates

    static func format(_ components: DateComponents?) -> String? {
        guard let components, let year = components.year, let month = components.month,
              let day = components.day else { return nil }
        guard components.hour != nil else { return String(format: "%04d-%02d-%02d", year, month, day) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = components.timeZone ?? .current
        return calendar.date(from: components).map(iso)
    }

    static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    // MARK: Priority

    static func priorityValue(_ name: String) -> Int {
        ["high": 1, "medium": 5, "low": 9][name.lowercased()] ?? 0
    }

    static func priorityName(_ value: Int) -> String? {
        switch value {
        case 1...4: "high"
        case 5: "medium"
        case 6...9: "low"
        default: nil
        }
    }

    // MARK: Alarms

    static func alarm(from record: ReminderAlarmRecord) -> EKAlarm? {
        switch record.kind {
        case "absolute":
            guard let raw = record.absoluteDate, let date = ISO8601DateFormatter().date(from: raw) else { return nil }
            return EKAlarm(absoluteDate: date)
        case "relative":
            return record.relativeOffsetSeconds.map { EKAlarm(relativeOffset: TimeInterval($0)) }
        case "location":
            guard let latitude = record.latitude, let longitude = record.longitude else { return nil }
            let location = EKStructuredLocation(title: record.locationTitle ?? "Location")
            location.geoLocation = CLLocation(latitude: latitude, longitude: longitude)
            location.radius = record.radiusMeters ?? 100
            let alarm = EKAlarm()
            alarm.structuredLocation = location
            alarm.proximity = record.proximity == "leaving" ? .leave : .enter
            return alarm
        default:
            return nil
        }
    }

    static func alarmRecord(_ alarm: EKAlarm) -> ReminderAlarmRecord {
        if let location = alarm.structuredLocation {
            return ReminderAlarmRecord(
                kind: "location", locationTitle: location.title,
                latitude: location.geoLocation?.coordinate.latitude,
                longitude: location.geoLocation?.coordinate.longitude, radiusMeters: location.radius,
                proximity: alarm.proximity == .leave ? "leaving" : "arriving"
            )
        }
        if let date = alarm.absoluteDate {
            return ReminderAlarmRecord(kind: "absolute", absoluteDate: iso(date))
        }
        return ReminderAlarmRecord(kind: "relative", relativeOffsetSeconds: Int(alarm.relativeOffset))
    }

    // MARK: Colors

    static func color(named name: String) -> CGColor? {
        let map: [String: [CGFloat]] = [
            "red": [1.0, 0.23, 0.19], "orange": [1.0, 0.58, 0.0], "yellow": [1.0, 0.8, 0.0],
            "green": [0.3, 0.85, 0.39], "blue": [0.0, 0.48, 1.0], "purple": [0.69, 0.32, 0.87],
            "brown": [0.64, 0.52, 0.37], "cyan": [0.35, 0.78, 0.98],
            "gray": [91.0 / 255, 98.0 / 255, 106.0 / 255], "teal": [48.0 / 255, 176.0 / 255, 199.0 / 255]
        ]
        var rgb = map[name.lowercased()]
        if rgb == nil, name.hasPrefix("#"), name.count == 7, let value = Int(name.dropFirst(), radix: 16) {
            rgb = [16, 8, 0].map { CGFloat((value >> $0) & 0xFF) / 255 }
        }
        guard let rgb, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGColor(colorSpace: space, components: rgb + [1.0])
    }

    static func colorHex(_ color: CGColor?) -> String? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let parts = color?.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              parts.count >= 3 else { return nil }
        let rgb = parts.prefix(3).map { Int((min(1, max(0, $0)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", rgb[0], rgb[1], rgb[2])
    }
}

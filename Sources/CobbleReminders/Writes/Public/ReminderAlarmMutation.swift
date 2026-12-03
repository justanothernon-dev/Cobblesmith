// Adapted from remindctl (https://github.com/openclaw/remindctl), MIT License.
// Copyright (c) 2026 Peter Steinberger
// Permission is hereby granted, free of charge, to any person obtaining a copy of this software, subject to the
// conditions of the MIT License: the above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND.

import EventKit
import Foundation

/// Targeted alarm edits that keep triggers the caller did not ask to replace.
enum ReminderAlarmMutation {
    /// Applies the alarm part of an update: `clearAlarms` drops everything; otherwise only the replaced kind changes.
    static func apply(_ mutation: PublicReminderUpdateSpec, to reminder: EKReminder) {
        let existing = reminder.alarms ?? []
        if mutation.clearAlarms || !mutation.preserveNonPublicTriggers {
            existing.forEach(reminder.removeAlarm)
        }
        if mutation.clearAlarms {
            return
        }
        if let replacements = mutation.replaceDateAlarms {
            replaceDateAlarms(on: reminder, with: replacements)
        }
        if mutation.clearLocation || mutation.replaceLocationAlarm != nil {
            for alarm in reminder.alarms ?? [] where alarm.structuredLocation != nil {
                reminder.removeAlarm(alarm)
            }
        }
        if let location = mutation.replaceLocationAlarm, let alarm = EventKitReminderMapping.alarm(from: location) {
            reminder.addAlarm(alarm)
        }
    }

    /// Replaces absolute-date alarms and adds requested offsets, keeping existing relative and geofence alarms.
    static func replaceDateAlarms(on reminder: EKReminder, with records: [ReminderAlarmRecord]) {
        let current = reminder.alarms ?? []
        for alarm in current where alarm.structuredLocation == nil && alarm.absoluteDate != nil {
            reminder.removeAlarm(alarm)
        }
        let keptOffsets = Set(current.filter { $0.structuredLocation == nil && $0.absoluteDate == nil }
            .map(\.relativeOffset))
        for record in records {
            guard let alarm = EventKitReminderMapping.alarm(from: record) else { continue }
            if alarm.absoluteDate == nil, keptOffsets.contains(alarm.relativeOffset) { continue }
            reminder.addAlarm(alarm)
        }
    }
}

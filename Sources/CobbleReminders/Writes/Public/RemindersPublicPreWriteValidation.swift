import Foundation
import SmithCore

/// Raw schedule flags shared by `create` and `update`, checked in Phase 0 before any store call that writes.
struct ReminderScheduleInput: Sendable {
    var due: String?
    var clearDue = false
    var start: String?
    var alarms: [String] = []
    var recurrence: String?
    var recurrenceUntil: String?
    var recurrenceCount: Int?
    var clearRecurrence = false
    var targetHasDue = false
    var targetHasRecurrence = false
}

/// Parsed, validated schedule ready for a Phase 1 EventKit payload.
struct ReminderSchedule: Sendable {
    let due: ParsedReminderDate?
    let start: ParsedReminderDate?
    let alarms: [ReminderAlarmRecord]
    let recurrence: ReminderRecurrenceRecord?
}

/// Pure pre-write validation helpers (Phase 0) shared by public and private Reminders writes.
enum RemindersChecks {
    static func schedule(_ input: ReminderScheduleInput, now: Date, timeZone: TimeZone) throws -> ReminderSchedule {
        let due = try input.due.map { try RemindersDateParser.parse($0, now: now, timeZone: timeZone) }
        let start = try input.start.map { try RemindersDateParser.parse($0, now: now, timeZone: timeZone) }
        let hasDue = due != nil || (input.targetHasDue && !input.clearDue)
        var recurrence: ReminderRecurrenceRecord?
        if let expression = input.recurrence {
            recurrence = try RecurrenceBuilder.parse(
                expression, until: input.recurrenceUntil, count: input.recurrenceCount, timeZone: timeZone
            )
            guard hasDue else {
                throw SmithError(
                    code: "due_date_required_for_repeat", message: "A repeating Reminder needs a due date.",
                    exitCode: .usageError, hint: "Add --due, for example --due 2026-12-05 --repeat weekly."
                )
            }
        } else if input.recurrenceUntil != nil || input.recurrenceCount != nil {
            throw usage("repeat_rule_required", "A repeat end date or count needs --repeat.")
        } else if !hasDue && input.targetHasRecurrence && !input.clearRecurrence {
            throw SmithError(
                code: "due_date_required_for_repeat",
                message: "Cannot clear the due date while a repeat rule remains active.",
                exitCode: .usageError,
                hint: "Pass --clear-repeat together with --clear-due."
            )
        }
        let alarms = try input.alarms.map { try alarm($0, now: now, timeZone: timeZone) }
        if !hasDue, alarms.contains(where: { $0.kind == "relative" }) {
            throw usage("due_date_required_for_alarm_offset", "Alarm offsets such as -15m count back from a due date.")
        }
        return ReminderSchedule(due: due, start: start, alarms: alarms, recurrence: recurrence)
    }

    /// `-15m`, `-2h`, `-1d` become relative offsets; any exact timed value becomes an absolute alarm.
    static func alarm(_ raw: String, now: Date, timeZone: TimeZone) throws -> ReminderAlarmRecord {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("-"), let unit = text.last, let amount = Int(text.dropFirst().dropLast()), amount > 0 {
            let scale = ["m": 60, "h": 3_600, "d": 86_400][String(unit)]
            guard let scale else { throw usage("invalid_alarm", "Alarm offsets end in m, h, or d, as in -15m.") }
            let (seconds, overflow) = amount.multipliedReportingOverflow(by: scale)
            let (negated, negOverflow) = (0).subtractingReportingOverflow(seconds)
            guard !overflow && !negOverflow else {
                throw usage("invalid_alarm", "Alarm offset is out of range.")
            }
            return ReminderAlarmRecord(kind: "relative", relativeOffsetSeconds: negated)
        }
        let parsed = try RemindersDateParser.parse(raw, now: now, timeZone: timeZone)
        if parsed.isAllDay {
            let morning = try RemindersDateParser.parse("\(parsed.formatted) 09:00", now: now, timeZone: timeZone)
            return ReminderAlarmRecord(kind: "absolute", absoluteDate: morning.formatted)
        }
        return ReminderAlarmRecord(kind: "absolute", absoluteDate: parsed.formatted)
    }

    static func locationAlarm(_ geofence: ResolvedGeofence) -> ReminderAlarmRecord {
        ReminderAlarmRecord(
            kind: "location", locationTitle: geofence.title, latitude: geofence.latitude,
            longitude: geofence.longitude, radiusMeters: geofence.radiusMeters, proximity: geofence.proximity
        )
    }

    static func priority(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        let value = raw.lowercased()
        guard ["none", "low", "medium", "high"].contains(value) else {
            throw usage("invalid_priority", "Priority must be none, low, medium, or high.")
        }
        return value
    }

    static func title(_ raw: String) throws -> String {
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw usage("title_required", "A title is required.") }
        return title
    }

    static func color(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        guard EventKitReminderMapping.color(named: raw) != nil else {
            throw usage("invalid_color", "Use a color name such as red, orange, blue, or purple, or #RRGGBB.")
        }
        return raw
    }

    static func conflict(_ pairs: [(set: Bool, clear: Bool)], _ name: String) throws {
        if pairs.contains(where: { $0.set && $0.clear }) {
            throw usage("conflicting_flags", "Do not combine a value with its --clear flag (\(name)).")
        }
    }

    static func usage(_ code: String, _ message: String) -> SmithError {
        SmithError(code: code, message: message, exitCode: .usageError)
    }

    static func privateWriteUnavailable(_ fields: [String]) -> SmithError {
        SmithError(
            code: "private_write_unavailable",
            message: "These fields need the private ReminderKit write path, not available here: "
                + fields.joined(separator: ", ") + ".",
            exitCode: .runtimeOrUncertainFailure, retrySafe: true
        )
    }

    static func describe(_ rule: ReminderRecurrenceRecord) -> String {
        var parts = [rule.frequency]
        if rule.interval > 1 { parts.append("x\(rule.interval)") }
        let days = (rule.daysOfWeek ?? []) + (rule.daysOfMonth ?? []).map(String.init)
        if !days.isEmpty { parts.append(days.joined(separator: ",")) }
        if let count = rule.count { parts.append("count \(count)") }
        if let end = rule.endDate { parts.append("until \(end)") }
        return parts.joined(separator: " ")
    }
}

extension ReminderCreateRequest {
    var privateFields: [String] {
        let flags: [(String, Bool)] = [
            ("section", section != nil), ("parent", parentId != nil), ("flagged", flagged != nil),
            ("urgent", urgent != nil), ("early reminder", earlyReminder != nil), ("urls", !urls.isEmpty),
            ("tags", !tags.isEmpty), ("subtasks", !subtasks.isEmpty), ("images", !imagePaths.isEmpty),
            ("assign", assign != nil), ("messaging contact", messagingContact != nil), ("placement", placement != nil)
        ]
        return flags.filter(\.1).map(\.0)
    }
}

extension ReminderUpdateRequest {
    var privateFields: [String] {
        let flags: [(String, Bool)] = [
            ("section", section != nil || clearSection), ("parent", parentId != nil || promoteToTopLevel),
            ("flagged", flagged != nil), ("urgent", urgent != nil), ("early reminder", earlyReminder != nil),
            ("urls", !addURLs.isEmpty || replaceURLs != nil || clearURLs),
            ("tags", !addTags.isEmpty || replaceTags != nil || !removeTags.isEmpty || clearTags),
            ("subtasks", !subtasks.isEmpty), ("images", !imagePaths.isEmpty), ("assign", assign != nil || unassign),
            ("messaging contact", messagingContact != nil || clearMessagingContact)
        ]
        return flags.filter(\.1).map(\.0)
    }
}

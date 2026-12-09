import Foundation
import SmithCore

/// Raw schedule flags shared by `create` and `update`, checked before any store call.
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

/// Parsed, validated schedule ready for a `ReminderMutationSpec`.
struct ReminderSchedule: Sendable {
    let due: ParsedReminderDate?
    let start: ParsedReminderDate?
    let alarms: [ReminderAlarmRecord]
    let recurrence: ReminderRecurrenceRecord?
}

/// Pure pre-write validation shared by every Reminders write, run before any store call.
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
        let hex = raw.hasPrefix("#") && raw.count == 7 && raw.dropFirst().allSatisfy(\.isHexDigit)
        guard hex || ReminderAppearanceCatalog.colors.contains(raw.lowercased()) else {
            throw usage("invalid_color", "Use a color name such as red, orange, blue, or purple, or #RRGGBB.")
        }
        return raw
    }

    /// Tag names without their leading `#`, each non-blank.
    static func tags(_ raw: [String]) throws -> [String] {
        try raw.map { try title(String($0.drop(while: { $0 == "#" }))) }
    }

    /// Rich-link schemes: web links plus app links that open locally. Syntax only, with no DNS or address checks.
    static let urlSchemes: Set<String> = [
        "http", "https",
        "applenotes", "bear", "calshow", "craftdocs", "cursor", "devonthink", "drafts", "facetime",
        "facetime-audio", "fantastical", "figma", "goodnotes", "linear", "mailto", "maps", "message",
        "messages", "notes", "notion", "obsidian", "omnifocus", "raycast", "shortcuts", "slack", "sms",
        "tel", "things", "vscode", "x-apple-reminderkit", "x-devonthink-item", "zoommtg"
    ]

    static func url(_ value: String) throws -> String {
        let error = usage("invalid_url", "Use an http or https URL, or a supported app link.")
        guard value.rangeOfCharacter(from: .controlCharacters) == nil,
              !value.contains(where: { $0.isWhitespace || $0 == "\\" }),
              let url = URL(string: value), let scheme = url.scheme?.lowercased(), urlSchemes.contains(scheme),
              value.count > scheme.count + 1
        else { throw error }
        if scheme == "http" || scheme == "https", URLComponents(string: value)?.host?.isEmpty != false {
            throw error
        }
        return value
    }

    /// An Early Reminder offset such as `15m`, `2h`, `1d`, `1w`, or `1mo` before a due date; `clear` removes it.
    static func earlyReminder(_ raw: String?, hasDue: Bool) throws -> (token: String?, clear: Bool) {
        guard let raw else { return (nil, false) }
        if raw == "clear" { return (nil, true) }
        guard hasDue, raw.range(of: #"^[1-9][0-9]*(m|h|d|w|mo)$"#, options: .regularExpression) != nil else {
            throw usage("invalid_early_reminder", "An Early Reminder needs a due date and offset.")
        }
        return (raw, false)
    }

    /// Validated inline Subtask drafts and their parsed due dates, in order.
    static func subtasks(
        _ drafts: [ReminderSubtaskDraft], now: Date, timeZone: TimeZone
    ) throws -> (drafts: [ReminderSubtaskDraft], due: [DateComponents?]) {
        let parsed = try drafts.map { child in
            try child.due.map { try RemindersDateParser.parse($0, now: now, timeZone: timeZone) }
        }
        let checked = try zip(drafts, parsed).map { child, due in
            ReminderSubtaskDraft(
                title: try title(child.title), notes: child.notes, due: due?.formatted,
                priority: try priority(child.priority), flagged: child.flagged, tags: try tags(child.tags))
        }
        return (checked, parsed.map { $0?.components })
    }

    static func conflict(_ pairs: [(set: Bool, clear: Bool)], _ name: String) throws {
        if pairs.contains(where: { $0.set && $0.clear }) {
            throw usage("conflicting_flags", "Do not combine a value with its --clear flag (\(name)).")
        }
    }

    static func usage(_ code: String, _ message: String) -> SmithError {
        SmithError(code: code, message: message, exitCode: .usageError)
    }

    /// Matches one record by identifier or case-insensitive title.
    static func match<T>(
        _ raw: String, in records: [T], id: KeyPath<T, String>, title: KeyPath<T, String>,
        notFound: SmithError = SmithError(code: "not_found", message: "No matching target.", exitCode: .notFound)
    ) throws -> T {
        let target = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = records.filter {
            $0[keyPath: id].caseInsensitiveCompare(target) == .orderedSame
                || $0[keyPath: title].caseInsensitiveCompare(target) == .orderedSame
        }
        guard let match = matches.first else { throw notFound }
        guard matches.count == 1 else {
            throw SmithError(code: "ambiguous_target", message: "Pass the target UUID.", exitCode: .ambiguousTarget)
        }
        return match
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

extension RemindersWriteService {
    /// Resolves a When Messaging contact to phone and email handles before the commit.
    func messagingHandles(_ contact: String) throws -> (phones: [String], emails: [String]) {
        let email = contact.contains("@") && !contact.contains(where: \.isWhitespace)
        let phone = contact.hasPrefix("+") && contact.count > 1 && contact.dropFirst().allSatisfy(\.isNumber)
        if email || phone {
            let handle = try contactResolver?.resolveHandle(contact).normalizedHandle ?? contact
            return phone ? ([handle], []) : ([], [handle])
        }
        guard let contactResolver else {
            throw RemindersChecks.usage("handle_required", "Supply a phone or email.")
        }
        let card = try contactResolver.resolveByName(contact)
        guard !card.phoneHandles.isEmpty || !card.emailHandles.isEmpty else {
            throw RemindersChecks.usage("handle_required", "This contact has no phone or email.")
        }
        return (card.phoneHandles, card.emailHandles)
    }

    /// Resolves the Section, sharee, parent, and placement a mutation names, against its destination list.
    func resolveReferences(
        _ spec: inout ReminderMutationSpec, target: ReminderRecord?, in store: any RemindersStore
    ) throws {
        let listId = spec.reparentToListId ?? spec.listId
        if let raw = spec.sectionId {
            spec.sectionId = try section(raw, listId: listId, in: store).id
        }
        if let assign = spec.assignShareeId {
            let sharee = try sharee(assign, listId: listId, in: store)
            spec.assignShareeId = sharee.assignee
            spec.assignOriginatorId = sharee.originator
        }
        try validateHierarchy(&spec, target: target, in: store)
    }

    private func sharee(
        _ assign: String, listId: String, in store: any RemindersStore
    ) throws -> (assignee: String, originator: String) {
        let sharees = try store.sharees(listId: listId)
        guard let origin = sharees.first(where: { $0.currentUser == true }) else {
            throw RemindersChecks.usage("sharee_required", "No current user on this shared list.")
        }
        guard assign != "me" else { return (origin.id, origin.id) }
        let addressed = sharees.filter {
            $0.address?.replacingOccurrences(of: "mailto:", with: "").caseInsensitiveCompare(assign) == .orderedSame
        }
        let raw = addressed.count == 1 ? addressed[0].id : assign
        return (try RemindersChecks.match(raw, in: sharees, id: \.id, title: \.name).id, origin.id)
    }

    private func validateHierarchy(
        _ spec: inout ReminderMutationSpec, target: ReminderRecord?, in store: any RemindersStore
    ) throws {
        if let raw = spec.parentId {
            let parent = try self.target(ReminderTargetQuery(id: raw, listId: spec.listId), in: store)
            guard parent.parentId == nil, parent.id != target?.id, parent.listId == spec.listId,
                  spec.subtasks.isEmpty, target?.subtasks?.isEmpty != false, (target?.openSubtaskCount ?? 0) == 0
            else {
                throw RemindersChecks.usage("subtask_depth", "A parent must be top-level in the same list.")
            }
            spec.parentId = parent.id
        }
        if !spec.subtasks.isEmpty && target?.parentId != nil && !spec.promoteToTopLevel {
            throw RemindersChecks.usage("subtask_depth", "A Subtask cannot own Subtasks.")
        }
        if let placement = spec.placement {
            let parent = spec.parentId ?? (spec.promoteToTopLevel ? nil : target?.parentId)
            spec.placement = try normalizedPlacement(
                placement, item: target?.id, parent: parent, listId: spec.listId, in: store)
        }
    }
}

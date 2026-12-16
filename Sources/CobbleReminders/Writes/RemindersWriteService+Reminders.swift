import Foundation
import SmithCore

/// Reminder create, update, complete, and delete: validate and geocode outside the actor, then resolve targets
/// and commit one `ReminderKit` save inside it.
extension RemindersWriteService {
    public func create(_ request: ReminderCreateRequest) async throws -> RemindersWritePage {
        var draft = try createSpec(request)
        try requireAccess()
        draft.replaceLocationAlarm = try await resolveLocation(request.location)
        if let contact = request.messagingContact {
            (draft.messagingPhones, draft.messagingEmails) = try messagingHandles(contact)
        }
        let prepared = draft
        return try await run { store in
            var spec = prepared
            spec.listId = try destination(request, in: store).id
            try resolveReferences(&spec, target: nil, in: store)
            return try commit("create", spec: spec, before: nil, in: store)
        }
    }

    /// Applies one change set to each target; single-Reminder fields (`--title`, `--notes`, Subtasks, images)
    /// refuse more than one target.
    /// `completed` completes (`true`) or reopens (`false`) the targets and runs only on its own.
    public func update(
        targets: [String], _ request: ReminderUpdateRequest, completed: Bool? = nil
    ) async throws -> RemindersWritePage {
        if let completed {
            guard request == ReminderUpdateRequest() else {
                throw RemindersChecks.usage(
                    "conflicting_flags", "--completed runs on its own; send other changes separately."
                )
            }
            return try await setCompleted(targets: targets, completed: completed)
        }
        let single = [
            ("--title", request.newTitle != nil), ("--notes", request.notes != nil),
            ("--subtask", !request.subtasks.isEmpty), ("--image", !request.imagePaths.isEmpty)
        ].filter(\.1).map(\.0)
        if Set(targets).count > 1, !single.isEmpty {
            throw RemindersChecks.usage(
                "single_target_field", "\(single.joined(separator: ", ")) changes one Reminder; pass a single ID."
            )
        }
        guard request != ReminderUpdateRequest() else {
            throw RemindersChecks.usage("no_changes", "Pass at least one field to change.")
        }
        _ = try updateSpec(request)
        return try await eachTarget(targets, action: "update") { id in
            var one = request
            one.targetId = id
            return try await update(one)
        }
    }

    public func update(_ request: ReminderUpdateRequest) async throws -> RemindersWritePage {
        var draft = try updateSpec(request)
        try requireAccess()
        draft.replaceLocationAlarm = try await resolveLocation(request.location)
        if let contact = request.messagingContact {
            (draft.messagingPhones, draft.messagingEmails) = try messagingHandles(contact)
        }
        let prepared = draft
        return try await run { store in
            let item = try target(.init(
                id: request.targetId, title: request.matchTitle, list: request.list, account: request.account
            ), in: store)
            var spec = prepared
            spec.reminderId = item.id
            spec.listId = item.listId
            try applySchedule(request, target: item, to: &spec)
            try resolveReferences(&spec, target: item, in: store)
            guard !spec.fieldNames.isEmpty else {
                throw RemindersChecks.usage("no_changes", "Pass at least one field to change.")
            }
            return try commit("update", spec: spec, before: item, in: store)
        }
    }

    public func setCompleted(
        targets: [String],
        matchTitle: String? = nil,
        list: String? = nil,
        completed: Bool
    ) async throws -> RemindersWritePage {
        let action = completed ? "complete" : "reopen"
        let request = ReminderBatchRequest(action: action, targets: targets, matchTitle: matchTitle, list: list)
        return try await batch(request, field: "completed") { store, item in
            var spec = ReminderMutationSpec(reminderId: item.id, listId: item.listId)
            spec.completed = completed
            let saved = try store.applyReminderMutation(spec)
            // A repeating Reminder rolls forward: the same ID stays open at its next occurrence.
            let advanced = completed && saved.completed != true && item.recurrence != nil
            return Self.reminderReceipt(
                action, saved, changes: ReminderChanges.diff(before: item, after: saved),
                recurringAdvanced: advanced ? (item.dueDate, saved.dueDate) : nil
            )
        }
    }

    public func delete(
        targets: [String],
        matchTitle: String? = nil,
        list: String? = nil
    ) async throws -> RemindersWritePage {
        let request = ReminderBatchRequest(action: "delete", targets: targets, matchTitle: matchTitle, list: list)
        return try await batch(request, field: "deleted") { store, item in
            try store.deleteReminder(id: item.id, listId: item.listId)
            return Self.reminderReceipt("delete", item, deleted: true, changes: [
                .init(field: "deleted", before: "false", after: "true")
            ])
        }
    }

    /// Commits one mutation and diffs the before and after readbacks into a Write Receipt.
    private func commit(
        _ action: String, spec: ReminderMutationSpec, before: ReminderRecord?, in store: any RemindersStore
    ) throws -> RemindersWritePage {
        let saved: ReminderRecord
        do {
            saved = try store.applyReminderMutation(spec)
        } catch let error as NativeUncertainWrite {
            return uncertain(action: action, id: error.id, failed: spec.fieldNames, error: error)
        }
        let changes = ReminderChanges.diff(before: before, after: saved)
        return output([Self.reminderReceipt(action, saved, schedule: spec, changes: changes)])
    }

    /// Create destination precedence: `--list`, then the configured default list, then the parent's list, then the
    /// store's default list; every step honors the configured list scope.
    private func destination(
        _ request: ReminderCreateRequest, in store: any RemindersStore
    ) throws -> ReminderListRecord {
        if let raw = request.list { return try scopedList(raw, account: request.account, in: store) }
        if let fallback = config?.defaultList {
            return try scopedList(fallback.title, account: request.account ?? fallback.account, in: store)
        }
        if let parent = request.parentId {
            let item = try target(.init(id: parent, account: request.account), in: store)
            guard let list = try store.list(id: item.listId) else { throw RemindersNotFound.list() }
            return list
        }
        let list = try store.defaultList()
        guard Self.matchesAccount(request.account, name: list.account, id: list.accountId) else {
            throw RemindersChecks.usage("list_required", "Specify a destination Reminder List in that account.")
        }
        try policy.requireAllowed(list)
        return list
    }

    private func createSpec(_ request: ReminderCreateRequest) throws -> ReminderMutationSpec {
        var spec = ReminderMutationSpec(listId: "")
        spec.title = try RemindersChecks.title(request.title)
        spec.notes = request.notes
        spec.priority = try RemindersChecks.priority(request.priority)
        let schedule = try RemindersChecks.schedule(ReminderScheduleInput(
            due: request.due, start: request.start, alarms: request.alarms, recurrence: request.recurrence,
            recurrenceUntil: request.recurrenceUntil, recurrenceCount: request.recurrenceCount
        ), now: now(), timeZone: timeZone)
        spec.due = schedule.due
        spec.start = schedule.start
        spec.replaceDateAlarms = schedule.alarms.isEmpty ? nil : schedule.alarms
        spec.recurrence = schedule.recurrence
        if let location = request.location { try LocationInputGuard.validate(location) }
        (spec.earlyReminder, spec.clearEarlyReminder) = try RemindersChecks.earlyReminder(
            request.earlyReminder, hasDue: schedule.due != nil)
        spec.flagged = request.flagged
        spec.urgent = request.urgent
        spec.sectionId = request.section
        spec.parentId = request.parentId
        spec.addTags = try RemindersChecks.tags(request.tags)
        spec.addURLs = try request.urls.map(RemindersChecks.url)
        spec.images = try request.imagePaths.map(ReminderImageInput.init(path:))
        (spec.subtasks, spec.childDueComponents) = try RemindersChecks.subtasks(
            request.subtasks, now: now(), timeZone: timeZone)
        spec.assignShareeId = request.assign
        try request.placement?.validate()
        spec.placement = request.placement
        return spec
    }

    /// Checks every update flag that does not depend on the target before any store call.
    private func updateSpec(_ request: ReminderUpdateRequest) throws -> ReminderMutationSpec {
        try RemindersChecks.conflict([
            (request.due != nil, request.clearDue), (request.start != nil, request.clearStart),
            (request.notes != nil, request.clearNotes), (request.recurrence != nil, request.clearRecurrence),
            (request.location != nil, request.clearLocation),
            (!request.alarms.isEmpty, request.clearAlarms), (request.section != nil, request.clearSection),
            (request.parentId != nil, request.promoteToTopLevel), (request.assign != nil, request.unassign),
            (request.messagingContact != nil, request.clearMessagingContact),
            (request.clearURLs, request.replaceURLs != nil || !request.addURLs.isEmpty),
            (request.clearTags, request.replaceTags != nil || !request.addTags.isEmpty || !request.removeTags.isEmpty)
        ], "update")
        var spec = ReminderMutationSpec(listId: "")
        spec.title = try request.newTitle.map(RemindersChecks.title)
        spec.notes = request.notes
        spec.clearNotes = request.clearNotes
        spec.priority = try RemindersChecks.priority(request.priority)
        _ = try RemindersChecks.schedule(ReminderScheduleInput(
            due: request.due, clearDue: request.clearDue, start: request.start, alarms: request.alarms,
            recurrence: request.recurrence, recurrenceUntil: request.recurrenceUntil,
            recurrenceCount: request.recurrenceCount, clearRecurrence: request.clearRecurrence,
            targetHasDue: !request.clearDue
        ), now: now(), timeZone: timeZone)
        if let location = request.location { try LocationInputGuard.validate(location) }
        _ = try RemindersChecks.earlyReminder(request.earlyReminder, hasDue: !request.clearDue)
        spec.flagged = request.flagged
        spec.urgent = request.urgent
        spec.sectionId = request.section
        spec.clearSection = request.clearSection
        spec.parentId = request.parentId
        spec.promoteToTopLevel = request.promoteToTopLevel
        spec.addTags = try RemindersChecks.tags(request.addTags)
        spec.replaceTags = try request.replaceTags.map(RemindersChecks.tags)
        spec.removeTags = try RemindersChecks.tags(request.removeTags)
        spec.clearTags = request.clearTags
        spec.addURLs = try request.addURLs.map(RemindersChecks.url)
        spec.replaceURLs = try request.replaceURLs.map { try $0.map(RemindersChecks.url) }
        spec.clearURLs = request.clearURLs
        spec.images = try request.imagePaths.map(ReminderImageInput.init(path:))
        (spec.subtasks, spec.childDueComponents) = try RemindersChecks.subtasks(
            request.subtasks, now: now(), timeZone: timeZone)
        spec.assignShareeId = request.assign
        spec.clearAssignment = request.unassign
        spec.clearMessagingContact = request.clearMessagingContact
        return spec
    }

    /// Applies the schedule edits that depend on the target's current due date, repeat rule, and alarms.
    private func applySchedule(
        _ request: ReminderUpdateRequest, target: ReminderRecord, to spec: inout ReminderMutationSpec
    ) throws {
        let schedule = try RemindersChecks.schedule(ReminderScheduleInput(
            due: request.due, clearDue: request.clearDue, start: request.start, alarms: request.alarms,
            recurrence: request.recurrence, recurrenceUntil: request.recurrenceUntil,
            recurrenceCount: request.recurrenceCount, clearRecurrence: request.clearRecurrence,
            targetHasDue: target.dueDate != nil, targetHasRecurrence: target.recurrence != nil
        ), now: now(), timeZone: timeZone)
        spec.due = schedule.due
        spec.clearDue = request.clearDue
        spec.start = schedule.start
        spec.clearStart = request.clearStart
        spec.recurrence = schedule.recurrence
        spec.clearRecurrence = request.clearRecurrence
        spec.clearAlarms = request.clearAlarms
        // Clearing time alarms keeps a location (geofence) alarm; only `--clear location` removes that.
        spec.clearLocation = request.clearLocation
        if !schedule.alarms.isEmpty {
            // New date alarms replace absolute alarms but keep the target's existing relative offsets.
            let kept = (target.alarms ?? []).filter { $0.kind == "relative" }
            let added = schedule.alarms.filter { alarm in
                alarm.kind != "relative" || !kept.contains { $0.relativeOffsetSeconds == alarm.relativeOffsetSeconds }
            }
            spec.replaceDateAlarms = kept + added
        }
        let hasDue = !request.clearDue && (schedule.due != nil || target.dueDate != nil)
        (spec.earlyReminder, spec.clearEarlyReminder) = try RemindersChecks.earlyReminder(
            request.earlyReminder, hasDue: hasDue)
    }

    /// Resolves plural targets, then commits each, reporting per-item failures and Uncertain Writes.
    private func batch(
        _ request: ReminderBatchRequest, field: String,
        perform: @escaping @Sendable (any RemindersStore, ReminderRecord) throws -> ReminderWriteReceipt
    ) async throws -> RemindersWritePage {
        try RemindersChecks.conflict([(!request.targets.isEmpty, request.matchTitle != nil)], request.action)
        guard !request.targets.isEmpty || request.matchTitle != nil else {
            throw RemindersChecks.usage("target_required", "Pass at least one Reminder identifier.")
        }
        try requireAccess()
        return try await run { store in
            let resolved = resolveBatch(request, in: store)
            for case let (_, .failure(error)) in resolved where error.exitCode == .permissionOrGuardBlocked {
                throw error
            }
            if resolved.count == 1, case let .failure(error) = resolved[0].1 { throw error }
            let receipts = try resolved.map { raw, result in
                switch result {
                case let .failure(error):
                    return Self.failedReceipt(request.action, id: raw, error: error)
                case let .success(item):
                    do {
                        return try perform(store, item)
                    } catch let error as NativeUncertainWrite {
                        return Self.failedReceipt(request.action, id: item.id, error: error.failure, failed: field)
                    } catch {
                        let failure = RemindersRuntimeBridge.translateError(error)
                        if resolved.count == 1 { throw failure }
                        return Self.failedReceipt(request.action, id: item.id, error: failure)
                    }
                }
            }
            return output(receipts)
        }
    }

    private func resolveBatch(
        _ request: ReminderBatchRequest, in store: any RemindersStore
    ) -> [(String, Result<ReminderRecord, SmithError>)] {
        let queries = request.matchTitle.map {
            [($0, ReminderTargetQuery(title: $0, list: request.list, completedTitle: request.action == "reopen"))]
        } ?? request.targets.map { ($0, ReminderTargetQuery(id: $0, list: request.list)) }
        var seen: Set<String> = []
        return queries.compactMap { raw, query in
            do {
                let item = try target(query, in: store)
                return seen.insert("\(item.listId)/\(item.id)").inserted ? (raw, .success(item)) : nil
            } catch {
                return (raw, .failure(RemindersRuntimeBridge.translateError(error)))
            }
        }
    }

    static func failedReceipt(
        _ action: String, id: String, error: SmithError, failed: String? = nil
    ) -> ReminderWriteReceipt {
        ReminderWriteReceipt(
            action: action, status: failed == nil ? "failed" : "uncertain", id: id,
            retrySafe: failed == nil ? nil : false, failedFields: failed.map { [$0] } ?? [],
            nextCommand: failed == nil ? nil : "cobble reminders get \(id)",
            error: ReminderInlineError(code: error.code, message: error.message)
        )
    }
}

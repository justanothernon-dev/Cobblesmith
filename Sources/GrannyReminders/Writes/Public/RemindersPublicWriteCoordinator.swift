import Foundation
import GrannyCore

/// Phase 0 validation and public Phase 1 EventKit execution for Reminder and Reminder List writes.
struct RemindersPublicWriteCoordinator: Sendable {
    let actor: RemindersSerialActor
    let store: any RemindersPublicStore
    let geocoder: any RemindersGeocoder
    let timeZone: TimeZone
    let now: @Sendable () -> Date

    func create(_ request: ReminderCreateRequest) async throws -> RemindersWriteOutput {
        let privateFields = request.privateFields
        guard privateFields.isEmpty else { throw RemindersPhase0.privateWriteUnavailable(privateFields) }
        let title = try RemindersPhase0.title(request.title)
        let priority = try RemindersPhase0.priority(request.priority)
        let schedule = try RemindersPhase0.schedule(ReminderScheduleInput(
            due: request.due, start: request.start, alarms: request.alarms, recurrence: request.recurrence,
            recurrenceUntil: request.recurrenceUntil, recurrenceCount: request.recurrenceCount
        ), now: now(), timeZone: timeZone)
        try await requireAccess()
        let location = try await resolveLocation(request.location)
        var list: ReminderListRecord?
        if let raw = request.list {
            list = try RemindersWriteTargets.list(raw, account: request.account, in: try await run { try $0.lists() })
        }
        let spec = PublicReminderWriteSpec(
            title: title, listId: list?.id ?? "", notes: request.notes, due: schedule.due, start: schedule.start,
            priority: priority, alarms: schedule.alarms + [location].compactMap { $0 },
            recurrence: schedule.recurrence
        )
        let draft = ReminderReceiptDraft(
            action: "create", title: title, list: list, schedule: schedule,
            changes: ReminderChanges.create(spec, listTitle: list?.title)
        )
        guard !request.dryRun else { return output("create", [draft.receipt(record: nil, dryRun: true)], dryRun: true) }
        let created = try await run { try $0.createReminder(spec) }
        return output("create", [draft.receipt(record: created, dryRun: false)], dryRun: false)
    }

    func update(_ request: ReminderUpdateRequest) async throws -> RemindersWriteOutput {
        let privateFields = request.privateFields
        guard privateFields.isEmpty else { throw RemindersPhase0.privateWriteUnavailable(privateFields) }
        try RemindersPhase0.conflict([
            (request.due != nil, request.clearDue), (request.start != nil, request.clearStart),
            (request.notes != nil, request.clearNotes), (request.recurrence != nil, request.clearRecurrence),
            (request.location != nil, request.clearLocation), (!request.alarms.isEmpty, request.clearAlarms)
        ], "update")
        let priority = try RemindersPhase0.priority(request.priority)
        let newTitle = try request.newTitle.map(RemindersPhase0.title)
        try await requireAccess()
        let target = try await resolveTarget(request)
        let schedule = try RemindersPhase0.schedule(ReminderScheduleInput(
            due: request.due, clearDue: request.clearDue, start: request.start, alarms: request.alarms,
            recurrence: request.recurrence, recurrenceUntil: request.recurrenceUntil,
            recurrenceCount: request.recurrenceCount, targetHasDue: target.dueDate != nil
        ), now: now(), timeZone: timeZone)
        let location = try await resolveLocation(request.location)
        let spec = PublicReminderUpdateSpec(
            title: newTitle, notes: request.notes, clearNotes: request.clearNotes, due: schedule.due,
            clearDue: request.clearDue, start: schedule.start, clearStart: request.clearStart, priority: priority,
            replaceDateAlarms: schedule.alarms.isEmpty ? nil : schedule.alarms, replaceLocationAlarm: location,
            clearAlarms: request.clearAlarms, clearLocation: request.clearLocation,
            preserveNonPublicTriggers: !request.clearAlarms, recurrence: schedule.recurrence,
            clearRecurrence: request.clearRecurrence
        )
        let changes = ReminderChanges.update(spec, before: target)
        guard !changes.isEmpty else {
            throw RemindersPhase0.usage("no_changes", "Pass at least one field to change.")
        }
        let draft = ReminderReceiptDraft(
            action: "update", title: newTitle ?? target.title, list: nil, schedule: schedule, changes: changes
        )
        guard !request.dryRun else {
            return output("update", [draft.receipt(record: target, dryRun: true)], dryRun: true)
        }
        let updated = try await run { try $0.updateReminder(id: target.id, spec) }
        return output("update", [draft.receipt(record: updated, dryRun: false)], dryRun: false)
    }
}

extension RemindersPublicWriteCoordinator {
    /// Runs one synchronous store call on the serial actor that confines EventKit.
    func run<Value: Sendable>(_ body: @escaping @Sendable (any RemindersPublicStore) throws -> Value)
        async throws -> Value {
        let store = store
        return try await actor.runSynchronously { try body(store) }
    }

    func requireAccess() async throws {
        let status = try await run { $0.authorizationStatus() }
        guard status == .granted else {
            throw GrannyError(
                code: "reminders_permission_required", message: "Reminders full access is required to make changes.",
                exitCode: .permissionOrGuardBlocked, missingPermission: "reminders", status: status.rawValue,
                remediation: "Run granny authorize, or allow Full Access in System Settings > Privacy & Security > "
                    + "Reminders."
            )
        }
    }

    func resolveLocation(_ input: ReminderLocationInput?) async throws -> ReminderAlarmRecord? {
        guard let input else { return nil }
        try LocationInputGuard.validate(input)
        return RemindersPhase0.locationAlarm(try await geocoder.resolveGeofence(input))
    }

    func resolveTarget(_ request: ReminderUpdateRequest) async throws -> ReminderRecord {
        let items = try await run { try $0.reminders(includeCompleted: true) }
        var listId: String?
        if request.targetId == nil, let list = request.list {
            let lists = try await run { try $0.lists() }
            listId = try RemindersWriteTargets.list(list, account: request.account, in: lists).id
        }
        return try RemindersWriteTargets.reminder(
            id: request.targetId, title: request.matchTitle, listId: listId, in: items
        )
    }

    func output(
        _ command: String,
        _ receipts: [ReminderWriteReceipt],
        dryRun: Bool,
        exitCode: GrannyExitCode = .success
    ) -> RemindersWriteOutput {
        let failed = receipts.filter { $0.status == "failed" }.count
        let meta = RemindersMeta(
            command: "reminders \(command)", partialFailure: failed > 0 && failed < receipts.count, dryRun: dryRun
        )
        return RemindersWriteOutput(meta: meta, results: receipts, exitCode: failed > 0 ? .genericFailure : exitCode)
    }
}

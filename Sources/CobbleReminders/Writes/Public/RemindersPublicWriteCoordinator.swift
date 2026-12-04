import Foundation
import SmithCore
import SmithIdentity

/// Phase 0 validation and public Phase 1 EventKit execution for Reminder and Reminder List writes.
struct RemindersPublicWriteCoordinator: Sendable {
    let actor: RemindersSerialActor
    let store: any RemindersPublicStore
    let privateStore: (any RemindersPrivateStore)?
    let config: CobbleRemindersConfig?
    let contactResolver: ContactResolver?
    let geocoder: any RemindersGeocoder
    let timeZone: TimeZone
    let now: @Sendable () -> Date

    func create(_ request: ReminderCreateRequest) async throws -> RemindersWriteOutput {
        let privateFields = request.privateFields
        guard privateFields.isEmpty || privateStore != nil else {
            throw RemindersChecks.privateWriteUnavailable(privateFields)
        }
        let title = try RemindersChecks.title(request.title)
        let priority = try RemindersChecks.priority(request.priority)
        let schedule = try RemindersChecks.schedule(ReminderScheduleInput(
            due: request.due, start: request.start, alarms: request.alarms, recurrence: request.recurrence,
            recurrenceUntil: request.recurrenceUntil, recurrenceCount: request.recurrenceCount
        ), now: now(), timeZone: timeZone)
        try validatePreAccessCreate(request, hasDue: schedule.due != nil)
        try await requireAccess()
        let location = try await resolveLocation(request.location)
        let list = try await destination(request)
        let plan = try await prepare(request.privatePlan(listId: list?.id ?? ""), fields: privateFields,
                                     contact: request.messagingContact, hasDue: schedule.due != nil, target: nil)
        let spec = PublicReminderWriteSpec(
            title: title, listId: list?.id ?? "", notes: request.notes, due: schedule.due, start: schedule.start,
            priority: priority, alarms: schedule.alarms + [location].compactMap { $0 },
            recurrence: schedule.recurrence, schemeCompatibleURL: plan?.webURL
        )
        let publicChanges = ReminderChanges.create(spec, listTitle: list?.title)
        let changes = publicChanges + ReminderChanges.privateCreate(plan, contact: request.messagingContact)
        let draft = ReminderReceiptDraft(
            action: "create", title: title, list: list, schedule: schedule,
            changes: changes, publicFields: publicChanges.map(\.field)
        )
        guard !request.dryRun else { return output("create", [draft.receipt(record: nil, dryRun: true)], dryRun: true) }
        return try await commit(draft: draft, plan: plan, fields: privateFields) { store in
            try store.createReminderWithIdentity(spec)
        }
    }

    func update(_ request: ReminderUpdateRequest) async throws -> RemindersWriteOutput {
        let privateFields = request.privateFields
        guard privateFields.isEmpty || privateStore != nil else {
            throw RemindersChecks.privateWriteUnavailable(privateFields)
        }
        let priority = try RemindersChecks.priority(request.priority)
        let newTitle = try request.newTitle.map(RemindersChecks.title)
        try validatePreAccessUpdate(request)
        try await requireAccess()
        let resolved = try await resolveTarget(request)
        let target = resolved.nativeRecord
        let schedule = try RemindersChecks.schedule(ReminderScheduleInput(
            due: request.due, clearDue: request.clearDue, start: request.start, alarms: request.alarms,
            recurrence: request.recurrence, recurrenceUntil: request.recurrenceUntil,
            recurrenceCount: request.recurrenceCount, clearRecurrence: request.clearRecurrence,
            targetHasDue: target.dueDate != nil, targetHasRecurrence: target.recurrence != nil
        ), now: now(), timeZone: timeZone)
        let location = try await resolveLocation(request.location)
        let plan = try await prepare(request.privatePlan(target: target), fields: privateFields,
                                     contact: request.messagingContact, hasDue: !request.clearDue
                                        && (schedule.due != nil || target.dueDate != nil), target: target)
        let spec = makeUpdateSpec(
            request, newTitle: newTitle, priority: priority, schedule: schedule,
            extras: (location, plan)
        )
        let beforeState = try await enrichedBeforeState(target, needsPrivate: !privateFields.isEmpty)
        let publicChanges = ReminderChanges.update(spec, before: beforeState)
        let changes = publicChanges + ReminderChanges.privateUpdate(plan, contact: request.messagingContact,
                                                                    before: beforeState)
        guard !changes.isEmpty || plan != nil else {
            throw RemindersChecks.usage("no_changes", "Pass at least one field to change.")
        }
        let draft = ReminderReceiptDraft(
            action: "update", title: newTitle ?? target.title, list: nil, schedule: schedule,
            changes: changes, publicFields: publicChanges.map(\.field), nativeId: target.id
        )
        guard !request.dryRun else {
            return output("update", [draft.receipt(record: target, dryRun: true)], dryRun: true)
        }
        let touchesPublic = !publicChanges.isEmpty || spec.schemeCompatibleURL != nil || spec.clearURL
        let preserve = (!request.clearAlarms && touchesPublic) ? target : nil
        return try await commit(draft: draft, plan: plan, fields: privateFields, preserveTriggersFrom: preserve) {
            let record = touchesPublic
                ? try $0.updateReminder(id: $0.writeIdentifier(for: resolved.publicRecord), spec) : target
            return (record, target.id)
        }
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
            throw SmithError(
                code: "reminders_permission_required", message: "Reminders full access is required to make changes.",
                exitCode: .permissionOrGuardBlocked, missingPermission: "reminders", status: status.rawValue,
                remediation: "Run cobble authorize, or allow Full Access in System Settings > Privacy & Security > "
                    + "Reminders."
            )
        }
    }

    func resolveLocation(_ input: ReminderLocationInput?) async throws -> ReminderAlarmRecord? {
        guard let input else { return nil }
        try LocationInputGuard.validate(input)
        return RemindersChecks.locationAlarm(try await geocoder.resolveGeofence(input))
    }

    func resolveTarget(_ request: ReminderUpdateRequest) async throws -> ResolvedReminderTarget {
        var listId: String?
        if let list = request.list { listId = try await scopedList(list, account: request.account).id }
        let items = try await run { try $0.reminders(includeCompleted: true) }
        let scoped = items.filter { item in
            (listId == nil || item.listId == listId) && (request.account == nil || item.account == request.account)
                && (request.targetId != nil || policy.allows(.init(id: item.listId, title: item.listTitle)))
        }
        let target = try await run { [listId] _ in
            var index = RemindersSplitIdentityIndex(items: scoped, privateStore: privateStore)
            if let rawId = request.targetId, request.matchTitle == nil {
                return try index.reminder(id: rawId)
            }
            let record = try RemindersWriteTargets.reminder(
                id: request.targetId, title: request.matchTitle, listId: listId, in: scoped
            )
            return try index.target(for: record)
        }
        let item = target.publicRecord
        try policy.requireAllowed(.init(id: item.listId, title: item.listTitle, account: item.account))
        return target
    }

    func output(
        _ command: String,
        _ receipts: [ReminderWriteReceipt],
        dryRun: Bool,
        exitCode: SmithExitCode = .success
    ) -> RemindersWriteOutput {
        let uncertainCount = receipts.count { $0.status == "uncertain" }
        let failed = receipts.count { $0.status == "failed" } + uncertainCount
        let meta = RemindersMeta(
            command: "reminders \(command)", partialFailure: failed > 0 && failed < receipts.count, dryRun: dryRun
        )
        let resolvedExit: SmithExitCode = uncertainCount > 0
            ? .runtimeOrUncertainFailure
            : (failed > 0 ? .genericFailure : exitCode)
        return RemindersWriteOutput(meta: meta, results: receipts, exitCode: resolvedExit)
    }

    private func enrichedBeforeState(_ target: ReminderRecord, needsPrivate: Bool) async throws -> ReminderRecord {
        guard needsPrivate, let privateStore else { return target }
        return try await run { _ in (try? privateStore.checkedDetails(target)) ?? target }
    }

    private func validatePreAccessCreate(_ request: ReminderCreateRequest, hasDue: Bool) throws {
        if let location = request.location { try LocationInputGuard.validate(location) }
        guard !request.privateFields.isEmpty else { return }
        var prePlan = request.privatePlan(listId: "")
        try prePlan.validate(hasDue: hasDue, now: now(), zone: timeZone)
    }

    private func validatePreAccessUpdate(_ request: ReminderUpdateRequest) throws {
        try RemindersChecks.conflict([
            (request.due != nil, request.clearDue), (request.start != nil, request.clearStart),
            (request.notes != nil, request.clearNotes), (request.recurrence != nil, request.clearRecurrence),
            (request.location != nil, request.clearLocation), (request.location != nil, request.clearAlarms),
            (!request.alarms.isEmpty, request.clearAlarms)
        ], "update")
        if let location = request.location { try LocationInputGuard.validate(location) }
        if let due = request.due { _ = try RemindersDateParser.parse(due, now: now(), timeZone: timeZone) }
        if let start = request.start { _ = try RemindersDateParser.parse(start, now: now(), timeZone: timeZone) }
        for alarm in request.alarms { _ = try RemindersChecks.alarm(alarm, now: now(), timeZone: timeZone) }
        if let recurrence = request.recurrence {
            _ = try RecurrenceBuilder.parse(
                recurrence, until: request.recurrenceUntil, count: request.recurrenceCount, timeZone: timeZone
            )
        }
        guard !request.privateFields.isEmpty else { return }
        var prePlan = request.privatePlan(target: .init(id: "", title: "", listId: "", listTitle: ""))
        try prePlan.validate(hasDue: !request.clearDue, now: now(), zone: timeZone)
    }

    private func makeUpdateSpec(
        _ request: ReminderUpdateRequest,
        newTitle: String?,
        priority: String?,
        schedule: ReminderSchedule,
        extras: (location: ReminderAlarmRecord?, plan: PrivateReminderMutationPlan?)
    ) -> PublicReminderUpdateSpec {
        PublicReminderUpdateSpec(
            title: newTitle, notes: request.notes, clearNotes: request.clearNotes, due: schedule.due,
            clearDue: request.clearDue, start: schedule.start, clearStart: request.clearStart, priority: priority,
            replaceDateAlarms: schedule.alarms.isEmpty ? nil : schedule.alarms, replaceLocationAlarm: extras.location,
            clearAlarms: request.clearAlarms, clearLocation: request.clearLocation,
            preserveNonPublicTriggers: !request.clearAlarms, recurrence: schedule.recurrence,
            clearRecurrence: request.clearRecurrence, schemeCompatibleURL: extras.plan?.webURL,
            clearURL: request.clearURLs || (request.replaceURLs != nil && extras.plan?.webURL == nil)
        )
    }
}

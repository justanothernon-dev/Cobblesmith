import Foundation
import SmithCore
import SmithIdentity

/// Read-only query & export facade for `CobbleReminders`.
public struct RemindersReadService: Sendable {
    public let storesDirectory: URL?
    public let config: CobbleRemindersConfig?
    public let timeZone: TimeZone
    public let now: @Sendable () -> Date
    private let executor: RemindersReadExecutor
    private let dates: RemindersReadDates

    public init(
        actor: RemindersSerialActor = RemindersSerialActor(),
        storesDirectory: URL? = nil,
        config: CobbleRemindersConfig? = nil,
        timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = { Date() },
        permissions: (@Sendable () -> (fullDiskAccess: TCCGrantState, reminders: RemindersAccessStatus))? = nil,
        fallbackReader: (any RemindersEventKitFallbackReading)? = nil,
        deletedReader: (any RemindersDeletedReading)? = nil
    ) {
        self.storesDirectory = storesDirectory
        self.config = config
        self.timeZone = timeZone
        self.now = now
        dates = RemindersReadDates(timeZone: timeZone)
        let directory = storesDirectory ?? SmithPaths.homeDirectoryURL().appendingPathComponent(
            "Library/Group Containers/group.com.apple.reminders/Container_v1/Stores", isDirectory: true
        )
        executor = RemindersReadExecutor(
            actor: actor, directory: directory, dates: dates, policy: .init(config: config), permissions: permissions,
            fallbackReader: fallbackReader, deletedReader: deletedReader
        )
    }

    public func today(
        options: RemindersReadOptions = .init()
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try window(.days(kind: "today", offset: 0, count: 1), options: options)
    }

    public func tomorrow(
        options: RemindersReadOptions = .init()
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try window(.days(kind: "tomorrow", offset: 1, count: 1), options: options)
    }

    public func week(
        options: RemindersReadOptions = .init()
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try window(.days(kind: "week", offset: 0, count: 7), options: options)
    }

    public func upcoming(
        days: Int,
        options: RemindersReadOptions = .init()
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try window(.days(kind: "upcoming", offset: 0, count: days), options: options)
    }

    public func overdue(
        options: RemindersReadOptions = .init()
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try window(.overdue(beforeTodayOnly: options.beforeTodayOnly), options: options)
    }

    public func nowWindow(
        options: RemindersReadOptions = .init()
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try window(.now, options: options)
    }

    public func due(
        from: String,
        to endBound: String,
        options: RemindersReadOptions = .init()
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try window(.due(from: from, end: endBound), options: options)
    }

    public func list(
        options: RemindersReadOptions = .init()
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try executor.reminders("list", options: options)
    }

    public func get(
        id identifier: String,
        view: OutputView = .full
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try executor.reminders("get", options: .init(includeCompleted: true, view: view), identifier: identifier)
    }

    public func search(
        query: String,
        options: RemindersReadOptions = .init()
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try executor.reminders("search", options: options, query: query)
    }

    public func lists(includeAll: Bool = false) throws -> SmithPage<RemindersOutcomeExtras, ReminderListRecord> {
        try executor.lists(includeAll: includeAll)
    }

    public func groups() throws -> SmithPage<RemindersOutcomeExtras, ReminderGroupRecord> {
        try executor.groups()
    }

    public func sections(
        list: String,
        account: String? = nil
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderSectionSummary> {
        try executor.sections(list: list, account: account)
    }

    public func tags() throws -> SmithPage<RemindersOutcomeExtras, ReminderTagRecord> {
        try executor.tags()
    }

    public func smartLists(
        view: OutputView = .summary
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderSmartListRecord> {
        try executor.smartLists(view: view)
    }

    public func templates(
        view: OutputView = .summary
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderTemplateRecord> {
        try executor.templates(view: view)
    }

    public func deleted() throws -> SmithPage<RemindersOutcomeExtras, DeletedReminderRecord> {
        try executor.deleted()
    }

    public func sharees(
        list: String,
        account: String? = nil
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderShareeRecord> {
        try executor.sharees(list: list, account: account)
    }

    public func export(
        format: String = "json",
        options: RemindersReadOptions = .init(view: .full)
    ) throws -> RemindersExportOutput {
        try executor.export(format: format, options: options)
    }

    private func window(
        _ request: RemindersWindowEvaluator.Request, options: RemindersReadOptions
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        let window = try RemindersWindowEvaluator(request, now: now(), dates: dates)
        return try executor.reminders(window.bounds.kind, options: options, window: window)
    }
}

/// Three-stage (`Phase 0` -> `Phase 1 EventKit` -> `Phase 2 REMSaveRequest + REMStore readback`) write facade.
public struct RemindersWriteService: Sendable {
    public let actor: RemindersSerialActor
    public let config: CobbleRemindersConfig?
    public let timeZone: TimeZone
    public let now: @Sendable () -> Date
    private let publicStore: (any RemindersPublicStore)?
    private let privateStore: (any RemindersPrivateStore)?
    private let geocoder: (any RemindersGeocoder)?
    private let contactResolver: ContactResolver?

    public init(
        actor: RemindersSerialActor = RemindersSerialActor(),
        publicStore: (any RemindersPublicStore)? = nil,
        privateStore: (any RemindersPrivateStore)? = nil,
        geocoder: (any RemindersGeocoder)? = nil,
        contactResolver: ContactResolver? = nil,
        config: CobbleRemindersConfig? = nil,
        timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.actor = actor
        self.publicStore = publicStore
        self.privateStore = privateStore ?? (publicStore == nil ? LiveCRKRemindersPrivateStore() : nil)
        self.geocoder = geocoder
        self.contactResolver = contactResolver
        self.config = config
        self.timeZone = timeZone
        self.now = now
    }

    public func create(_ request: ReminderCreateRequest) async throws -> RemindersWritePage {
        try await publicWrites.create(request)
    }

    public func update(_ request: ReminderUpdateRequest) async throws -> RemindersWritePage {
        try await publicWrites.update(request)
    }

    public func setCompleted(
        targets: [String],
        matchTitle: String? = nil,
        list: String? = nil,
        completed: Bool,
        dryRun: Bool = false
    ) async throws -> RemindersWritePage {
        try await publicWrites.setCompleted(ReminderBatchRequest(
            action: completed ? "complete" : "uncomplete", targets: targets, matchTitle: matchTitle, list: list,
            dryRun: dryRun
        ), completed: completed)
    }

    public func delete(
        targets: [String],
        matchTitle: String? = nil,
        list: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWritePage {
        try await publicWrites.delete(ReminderBatchRequest(
            action: "delete", targets: targets, matchTitle: matchTitle, list: list, dryRun: dryRun
        ))
    }

    public func move(_ request: ReminderMoveRequest) async throws -> RemindersWritePage {
        try await publicWrites.move(request)
    }

    public func reorder(_ request: ReminderReorderRequest) async throws -> RemindersWritePage {
        try await publicWrites.reorder(request)
    }

    public func createList(
        title: String,
        account: String? = nil,
        group: String? = nil,
        appearance: ReminderListAppearanceInput? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWritePage {
        try await publicWrites.createList(
            title: title, account: account, group: group, appearance: appearance, dryRun: dryRun
        )
    }

    public func updateList(
        target: String,
        account: String? = nil,
        newTitle: String? = nil,
        group: String? = nil,
        clearGroup: Bool = false,
        appearance: ReminderListAppearanceInput? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWritePage {
        try await publicWrites.updateList(
            target: target, account: account, newTitle: newTitle, group: group, clearGroup: clearGroup,
            appearance: appearance, dryRun: dryRun
        )
    }

    public func deleteList(
        target: String,
        account: String? = nil,
        force: Bool = false,
        dryRun: Bool = false
    ) async throws -> RemindersWritePage {
        try await publicWrites.deleteList(target: target, account: account, force: force, dryRun: dryRun)
    }

    /// Public EventKit writes, defaulting to the live store and the 10-second `MKGeocodingRequest` resolver.
    var publicWrites: RemindersPublicWriteCoordinator {
        RemindersPublicWriteCoordinator(
            actor: actor, store: publicStore ?? LiveEventKitRemindersStore(),
            privateStore: privateStore, config: config, contactResolver: contactResolver,
            geocoder: geocoder ?? LiveLocationTriggerResolver(), timeZone: timeZone, now: now
        )
    }
}

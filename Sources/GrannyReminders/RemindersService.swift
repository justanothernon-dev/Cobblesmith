import Foundation
import GrannyCore

/// Read-only query & export facade for `GrannyReminders`.
public struct RemindersReadService: Sendable {
    public let storesDirectory: URL?
    public let config: GrannyRemindersConfig?
    public let timeZone: TimeZone
    public let now: @Sendable () -> Date
    private let permissions: @Sendable () -> (fullDiskAccess: TCCGrantState, reminders: RemindersAccessStatus)
    private let fallbackReader: (any RemindersEventKitFallbackReading)?
    private let deletedReader: (any RemindersDeletedReading)?

    public init(
        storesDirectory: URL? = nil,
        config: GrannyRemindersConfig? = nil,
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
        self.permissions = permissions ?? { (.denied, .notDetermined) }
        self.fallbackReader = fallbackReader
        self.deletedReader = deletedReader
    }

    public func today(options: RemindersReadOptions = .init()) throws -> RemindersReadOutput<ReminderRecord> {
        throw unimplemented("today")
    }

    public func tomorrow(options: RemindersReadOptions = .init()) throws -> RemindersReadOutput<ReminderRecord> {
        throw unimplemented("tomorrow")
    }

    public func week(options: RemindersReadOptions = .init()) throws -> RemindersReadOutput<ReminderRecord> {
        throw unimplemented("week")
    }

    public func upcoming(
        days: Int,
        options: RemindersReadOptions = .init()
    ) throws -> RemindersReadOutput<ReminderRecord> {
        throw unimplemented("upcoming")
    }

    public func overdue(options: RemindersReadOptions = .init()) throws -> RemindersReadOutput<ReminderRecord> {
        throw unimplemented("overdue")
    }

    public func nowWindow(options: RemindersReadOptions = .init()) throws -> RemindersReadOutput<ReminderRecord> {
        throw unimplemented("now")
    }

    public func due(
        from: String,
        to endBound: String,
        options: RemindersReadOptions = .init()
    ) throws -> RemindersReadOutput<ReminderRecord> {
        throw unimplemented("due")
    }

    public func list(options: RemindersReadOptions = .init()) throws -> RemindersReadOutput<ReminderRecord> {
        throw unimplemented("list")
    }

    public func get(id: String) throws -> RemindersReadOutput<ReminderRecord> {
        throw unimplemented("get")
    }

    public func search(
        query: String,
        options: RemindersReadOptions = .init()
    ) throws -> RemindersReadOutput<ReminderRecord> {
        throw unimplemented("search")
    }

    public func lists(includeAll: Bool = false) throws -> RemindersReadOutput<ReminderListRecord> {
        throw unimplemented("lists")
    }

    public func groups() throws -> RemindersReadOutput<ReminderGroupRecord> {
        throw unimplemented("groups")
    }

    public func sections(list: String, account: String? = nil) throws -> RemindersReadOutput<ReminderSectionSummary> {
        throw unimplemented("sections")
    }

    public func tags() throws -> RemindersReadOutput<ReminderTagRecord> {
        throw unimplemented("tags")
    }

    public func smartLists() throws -> RemindersReadOutput<ReminderSmartListRecord> {
        throw unimplemented("smart-lists")
    }

    public func templates() throws -> RemindersReadOutput<ReminderTemplateRecord> {
        throw unimplemented("templates")
    }

    public func deleted() throws -> RemindersReadOutput<DeletedReminderRecord> {
        throw unimplemented("deleted")
    }

    public func sharees(list: String, account: String? = nil) throws -> RemindersReadOutput<ReminderShareeRecord> {
        throw unimplemented("sharees")
    }

    public func export(
        format: String = "json",
        options: RemindersReadOptions = .init()
    ) throws -> RemindersExportOutput {
        throw unimplemented("export")
    }

    private func unimplemented(_ name: String) -> GrannyError {
        GrannyError(code: "unimplemented", message: "RemindersReadService.\(name) is not yet implemented.")
    }
}

/// Three-stage (`Phase 0` -> `Phase 1 EventKit` -> `Phase 2 REMSaveRequest + REMStore readback`) write facade.
public struct RemindersWriteService: Sendable {
    public let actor: RemindersSerialActor
    public let config: GrannyRemindersConfig?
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
        config: GrannyRemindersConfig? = nil,
        timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.actor = actor
        self.publicStore = publicStore
        self.privateStore = privateStore
        self.geocoder = geocoder
        self.contactResolver = contactResolver
        self.config = config
        self.timeZone = timeZone
        self.now = now
    }

    public func create(_ request: ReminderCreateRequest) async throws -> RemindersWriteOutput {
        try await publicWrites.create(request)
    }

    public func update(_ request: ReminderUpdateRequest) async throws -> RemindersWriteOutput {
        try await publicWrites.update(request)
    }

    public func setCompleted(
        targets: [String],
        matchTitle: String? = nil,
        list: String? = nil,
        completed: Bool,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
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
    ) async throws -> RemindersWriteOutput {
        try await publicWrites.delete(ReminderBatchRequest(
            action: "delete", targets: targets, matchTitle: matchTitle, list: list, dryRun: dryRun
        ))
    }

    public func move(_ request: ReminderMoveRequest) async throws -> RemindersWriteOutput {
        throw unimplemented("move")
    }

    public func reorder(_ request: ReminderReorderRequest) async throws -> RemindersWriteOutput {
        throw unimplemented("reorder")
    }

    public func createList(
        title: String,
        account: String? = nil,
        group: String? = nil,
        appearance: ReminderListAppearanceInput? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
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
    ) async throws -> RemindersWriteOutput {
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
    ) async throws -> RemindersWriteOutput {
        try await publicWrites.deleteList(target: target, account: account, force: force, dryRun: dryRun)
    }

    public func setListPinned(
        target: String,
        account: String? = nil,
        pinned: Bool,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("setListPinned")
    }

    public func createSection(
        title: String,
        list: String,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("createSection")
    }

    public func renameSection(
        target: String,
        list: String,
        newTitle: String,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("renameSection")
    }

    public func deleteSection(
        target: String,
        list: String,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("deleteSection")
    }

    public func reorderSection(
        target: String,
        list: String,
        placement: ReminderPlacementSpec,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("reorderSection")
    }

    public func createGroup(
        title: String,
        account: String? = nil,
        lists: [String] = [],
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("createGroup")
    }

    public func updateGroup(
        target: String,
        newTitle: String? = nil,
        orderedLists: [String]? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("updateGroup")
    }

    public func reorderGroup(
        target: String,
        account: String? = nil,
        placement: ReminderPlacementSpec,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("reorderGroup")
    }

    public func deleteGroup(
        target: String,
        deleteLists: Bool = false,
        force: Bool = false,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("deleteGroup")
    }

    public func createSmartList(
        title: String,
        account: String? = nil,
        filter: ReminderSmartListFilterInput,
        appearance: ReminderListAppearanceInput? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("createSmartList")
    }

    public func updateSmartList(
        target: String,
        newTitle: String? = nil,
        filter: ReminderSmartListFilterInput? = nil,
        appearance: ReminderListAppearanceInput? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("updateSmartList")
    }

    public func deleteSmartList(target: String, dryRun: Bool = false) async throws -> RemindersWriteOutput {
        throw unimplemented("deleteSmartList")
    }

    public func setSmartListPinned(
        target: String,
        pinned: Bool,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("setSmartListPinned")
    }

    public func createTemplate(
        title: String,
        fromList: String,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("createTemplate")
    }

    public func applyTemplate(
        target: String,
        newListTitle: String,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("applyTemplate")
    }

    public func deleteTemplate(target: String, dryRun: Bool = false) async throws -> RemindersWriteOutput {
        throw unimplemented("deleteTemplate")
    }

    public func restore(
        id: String,
        toList: String,
        account: String? = nil,
        dryRun: Bool = false
    ) async throws -> RemindersWriteOutput {
        throw unimplemented("restore")
    }

    /// Public EventKit writes, defaulting to the live store and the 10-second `CLGeocoder` resolver.
    private var publicWrites: RemindersPublicWriteCoordinator {
        RemindersPublicWriteCoordinator(
            actor: actor, store: publicStore ?? LiveEventKitRemindersStore(),
            geocoder: geocoder ?? LiveLocationTriggerResolver(), timeZone: timeZone, now: now
        )
    }

    private func unimplemented(_ name: String) -> GrannyError {
        GrannyError(code: "unimplemented", message: "RemindersWriteService.\(name) is not yet implemented.")
    }
}

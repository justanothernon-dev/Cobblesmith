import Foundation
import SmithCore
import SmithIdentity

/// Read-only query & export facade for `CobbleReminders`, served from the SQLite stores under Full Disk Access.
/// Recently Deleted is the one read that goes through `ReminderKit`.
public struct RemindersReadService: Sendable {
    public let storesDirectory: URL?
    public let config: CobbleRemindersConfig?
    public let timeZone: TimeZone
    public let now: @Sendable () -> Date
    let actor: RemindersSerialActor
    let directory: URL
    let dates: RemindersReadDates
    let policy: RemindersAccessPolicy
    let permissions: (@Sendable () -> (fullDiskAccess: TCCGrantState, reminders: RemindersAccessStatus))?
    let fetchDeleted: @Sendable () throws -> [DeletedReminderRecord]

    public init(
        actor: RemindersSerialActor = RemindersSerialActor(),
        storesDirectory: URL? = nil,
        config: CobbleRemindersConfig? = nil,
        timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = { Date() },
        permissions: (@Sendable () -> (fullDiskAccess: TCCGrantState, reminders: RemindersAccessStatus))? = nil,
        deleted: (@Sendable () throws -> [DeletedReminderRecord])? = nil
    ) {
        self.storesDirectory = storesDirectory
        self.config = config
        self.timeZone = timeZone
        self.now = now
        self.actor = actor
        directory = storesDirectory ?? SmithPaths.homeDirectoryURL().appendingPathComponent(
            "Library/Group Containers/group.com.apple.reminders/Container_v1/Stores", isDirectory: true
        )
        dates = RemindersReadDates(timeZone: timeZone)
        policy = .init(config: config)
        self.permissions = permissions
        fetchDeleted = deleted ?? { try LiveCRKRemindersStore().deletedReminders() }
    }

    public func today(
        options: RemindersReadOptions = .init()
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try window(
            .days(kind: "today", offset: 0, count: 1, includeCreatedToday: options.includeCreatedToday),
            options: options
        )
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
        try reminders("list", options: options)
    }

    public func get(
        id identifier: String,
        view: OutputView = .full
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try reminders("get", options: .init(includeCompleted: true, view: view), identifier: identifier)
    }

    public func search(
        query: String,
        options: RemindersReadOptions = .init()
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        try reminders("search", options: options, query: query)
    }

    private func window(
        _ request: RemindersWindowEvaluator.Request, options: RemindersReadOptions
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        let window = try RemindersWindowEvaluator(request, now: now(), dates: dates)
        return try reminders(window.bounds.kind, options: options, window: window)
    }
}

extension RemindersReadService {
    public func lists(includeAll: Bool = false) throws -> SmithPage<RemindersOutcomeExtras, ReminderListRecord> {
        let source = try read(.lists)
        let lists = source.snapshot.lists.unique(by: \.id).filter {
            !policy.isExcluded($0) && (includeAll || policy.allows($0))
        }
        return source.output(lists)
    }

    public func groups() throws -> SmithPage<RemindersOutcomeExtras, ReminderGroupRecord> {
        let source = try read(.lists)
        let lists = source.snapshot.lists.unique(by: \.id).filter(policy.allows)
        let byId = Dictionary(uniqueKeysWithValues: lists.map { ($0.id, $0) })
        let byGroup = Dictionary(grouping: lists, by: \.groupId)
        let groups = source.snapshot.groups.unique(by: \.id).map { group in
            let ordered = (group.childListIds ?? []).compactMap { byId[$0] }
            let orderedSet = Set(ordered.map(\.id))
            let members = ordered + (byGroup[group.id] ?? []).filter { !orderedSet.contains($0.id) }
            return ReminderGroupRecord(
                id: group.id, title: group.title, account: group.account, accountId: group.accountId,
                childListIds: members.map(\.id), childListTitles: members.map(\.title),
                openCount: members.reduce(0) { $0 + $1.openCount }
            )
        }
        return source.output(groups)
    }

    public func sections(
        list: String,
        account: String? = nil
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderSectionSummary> {
        let source = try read(.lists)
        let target = try policy.resolve(list, account: account, in: source.snapshot.lists.unique(by: \.id))
        return source.output(target.sections ?? [])
    }

    public func tags() throws -> SmithPage<RemindersOutcomeExtras, ReminderTagRecord> {
        let source = try read(.reminders)
        let listIDs = Set(source.snapshot.lists.filter(policy.allows).map(\.id))
        var totals: [String: Int] = [:]
        var open: [String: Int] = [:]
        for record in source.snapshot.reminders.unique(by: \.id) where listIDs.contains(record.listId) {
            for tag in record.tags ?? [] {
                totals[tag, default: 0] += 1
                if record.completed != true { open[tag, default: 0] += 1 }
            }
        }
        let tags = totals.keys.sorted().map { ReminderTagRecord(name: $0, openCount: open[$0] ?? 0,
                                                                totalCount: totals[$0] ?? 0) }
        return source.output(tags)
    }

    public func smartLists(
        view: OutputView = .summary
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderSmartListRecord> {
        let source = try read(.smartLists)
        let rows = source.snapshot.smartLists.unique(by: \.id).map { row in
            guard view == .summary else { return row }
            return ReminderSmartListRecord(
                id: row.id, title: row.title, kind: row.kind, smartListType: row.smartListType,
                account: row.account, color: row.color, emblem: row.emblem, pinned: row.pinned == true,
                filterEncoding: nil, filterSummary: row.filterSummary
            )
        }
        return source.output(rows)
    }

    public func templates(
        view: OutputView = .summary
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderTemplateRecord> {
        let source = try read(.templates)
        let rows = source.snapshot.templates.unique(by: \.id).map { row in
            guard view == .summary else { return row }
            return ReminderTemplateRecord(
                id: row.id, title: row.title, account: row.account, color: row.color, emblem: row.emblem,
                sectionCount: row.sectionCount, itemCount: row.itemCount, sections: [], itemTitles: []
            )
        }
        return source.output(rows)
    }

    public func sharees(
        list: String,
        account: String? = nil
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderShareeRecord> {
        let source = try read(.sharees)
        let target = try policy.resolve(list, account: account, in: source.snapshot.lists.unique(by: \.id))
        return source.output((source.snapshot.sharees[target.id] ?? []).unique(by: \.id))
    }

    public func deleted() throws -> SmithPage<RemindersOutcomeExtras, DeletedReminderRecord> {
        guard (permissions?().reminders ?? CobbleRemindersDomain.authorizationStatus()) == .granted else {
            throw Self.remindersRequired()
        }
        let fetch = fetchDeleted
        let records = try actor.performBlocking { try fetch() }
        let visible = records.filter(policy.allowsDeleted)
        return SmithPage(extras: RemindersOutcomeExtras(fidelity: .reminderKitDeleted), results: visible)
    }
}

extension RemindersReadService {
    /// Reads every store, failing closed when Full Disk Access is absent.
    func read(
        _ content: RemindersSQLiteReader.Content, window: RemindersWindowEvaluator? = nil,
        target: RemindersIdentifier.Query? = nil, visibleList: ((ReminderListRecord) -> Bool)? = nil
    ) throws -> RemindersReadSource {
        let access: TCCGrantState
        if let permissions {
            access = permissions().fullDiskAccess
        } else if storesDirectory == nil {
            access = LiveSystemEnvironment().fullDiskAccessState(executionMode: .permissionHost)
        } else {
            access = .granted
        }
        guard access == .granted else { throw Self.fullDiskAccessRequired() }
        var source = RemindersReadSource()
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            throw Self.fullDiskAccessRequired()
        }
        var firstError: (any Error)?
        var readAny = false
        for store in files.filter({ $0.hasPrefix("Data-") && $0.hasSuffix(".sqlite") }).sorted() {
            do {
                let reader = RemindersSQLiteReader(url: directory.appendingPathComponent(store), dates: dates)
                source.snapshot.merge(try reader.read(
                    content, window: window, target: target, visibleList: visibleList
                ))
                readAny = true
            } catch {
                if firstError == nil { firstError = error }
                source.storesSkipped.append(store)
                source.warnings.append("Could not read Reminders store \(store).")
            }
        }
        if !readAny, let firstError {
            guard (firstError as? SmithError)?.code == "reminders_store_access_denied" else { throw firstError }
            throw Self.fullDiskAccessRequired()
        }
        return source
    }

    private static func fullDiskAccessRequired() -> SmithError {
        SmithError(
            code: "full_disk_access_required", message: "Reading Reminders requires Full Disk Access.",
            exitCode: .permissionOrGuardBlocked, missingPermission: "full_disk_access",
            remediation: "Grant Full Disk Access to Cobblesmith.app in System Settings and retry."
        )
    }

    private static func remindersRequired() -> SmithError {
        SmithError(
            code: "reminders_permission_required", message: "Reminders Full Access is required.",
            exitCode: .permissionOrGuardBlocked, missingPermission: "reminders",
            remediation: "Run cobble authorize in an interactive terminal and grant Reminders Full Access."
        )
    }
}

struct RemindersReadSource {
    var snapshot = RemindersReadSnapshot()
    var storesSkipped: [String] = []
    var warnings: [String] = []

    func output<Item: Codable & Sendable & Equatable>(
        _ results: [Item], cursor: String? = nil, window: RemindersWindowBounds? = nil
    ) -> SmithPage<RemindersOutcomeExtras, Item> {
        SmithPage(
            outcome: SmithOutcome(nextCursor: cursor, warnings: warnings),
            extras: RemindersOutcomeExtras(storesSkipped: storesSkipped, window: window),
            results: results
        )
    }
}

extension Array {
    func unique<Key: Hashable>(by key: KeyPath<Element, Key>) -> Self {
        var seen: Set<Key> = []
        return filter { seen.insert($0[keyPath: key]).inserted }
    }
}

/// Single-save `ReminderKit` write facade; the write methods live in `Writes/RemindersWriteService+*.swift`.
public struct RemindersWriteService: Sendable {
    public let actor: RemindersSerialActor
    public let config: CobbleRemindersConfig?
    public let timeZone: TimeZone
    public let now: @Sendable () -> Date
    let store: any RemindersStore
    let permissions: @Sendable () -> RemindersAccessStatus
    let geocoder: any RemindersGeocoder
    let contactResolver: ContactResolver?

    public init(
        actor: RemindersSerialActor = RemindersSerialActor(),
        store: (any RemindersStore)? = nil,
        permissions: (@Sendable () -> RemindersAccessStatus)? = nil,
        geocoder: (any RemindersGeocoder)? = nil,
        contactResolver: ContactResolver? = nil,
        config: CobbleRemindersConfig? = nil,
        timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.actor = actor
        self.store = store ?? LiveCRKRemindersStore()
        self.permissions = permissions ?? CobbleRemindersDomain.authorizationStatus
        self.geocoder = geocoder ?? LiveLocationTriggerResolver()
        self.contactResolver = contactResolver
        self.config = config
        self.timeZone = timeZone
        self.now = now
    }
}

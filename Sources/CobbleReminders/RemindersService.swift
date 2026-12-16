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

    /// `cobble reminders list`: one compact shape for every filter and time selection.
    public func list(
        options: RemindersReadOptions = .init()
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        let request = try Self.windowRequest(options)
        let window = try request.map { try RemindersWindowEvaluator($0, now: now(), dates: dates) }
        return try reminders(options: options, window: window)
    }

    /// Maps `--window`, `--overdue`, and `--from`/`--to` onto one evaluator request, rejecting combinations.
    static func windowRequest(_ options: RemindersReadOptions) throws -> RemindersWindowEvaluator.Request? {
        let hasRange = options.from != nil || options.end != nil
        guard [options.window != nil, options.overdue, hasRange].filter({ $0 }).count <= 1 else {
            throw RemindersChecks.usage("conflicting_window", "Choose one of --window, --overdue, or --from/--to.")
        }
        if options.createdToday, options.window != .today {
            throw RemindersChecks.usage("invalid_created_today", "--created-today requires --window today.")
        }
        if options.overdue { return .overdue }
        if hasRange {
            guard let from = options.from, let end = options.end else {
                throw RemindersChecks.usage("invalid_window", "Pass both --from and --to.")
            }
            return .range(from: from, end: end)
        }
        return options.window.map { request($0, createdToday: options.createdToday) }
    }

    private static func request(_ window: RemindersWindow, createdToday: Bool) -> RemindersWindowEvaluator.Request {
        switch window {
        case .today: return .days(kind: "today", offset: 0, count: 1, includeCreatedToday: createdToday)
        case .tomorrow: return .days(kind: "tomorrow", offset: 1, count: 1)
        case .now: return .now
        case let .days(count): return .days(kind: "\(count)d", offset: 0, count: count)
        case let .hours(count): return .hours(count)
        }
    }
}

extension RemindersReadService {
    /// `cobble reminders sidebar`: Reminder Lists (with their Sections), List Groups, Smart Lists, and Templates.
    public func sidebar(
        kinds: [ReminderSidebarKind] = ReminderSidebarKind.allCases,
        allLists: Bool = false
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderSidebarRow> {
        var rows: [ReminderSidebarRow] = []
        var warnings: [String] = []
        var skipped: [String] = []
        func merge<Item>(_ page: SmithPage<RemindersOutcomeExtras, Item>, _ wrap: (Item) -> ReminderSidebarRow) {
            rows += page.results.map(wrap)
            warnings += (page.outcome.warnings ?? []).filter { !warnings.contains($0) }
            skipped += (page.extras.storesSkipped ?? []).filter { !skipped.contains($0) }
        }
        let wanted = Set(kinds)
        if wanted.contains(.lists) { merge(try lists(includeAll: allLists), ReminderSidebarRow.list) }
        if wanted.contains(.groups) { merge(try groups(), ReminderSidebarRow.group) }
        if wanted.contains(.smartLists) { merge(try smartLists(), ReminderSidebarRow.smartList) }
        if wanted.contains(.templates) { merge(try templates(), ReminderSidebarRow.template) }
        return SmithPage(
            outcome: SmithOutcome(warnings: warnings),
            extras: RemindersOutcomeExtras(storesSkipped: skipped),
            results: rows
        )
    }

    func lists(includeAll: Bool = false) throws -> SmithPage<RemindersOutcomeExtras, ReminderListRecord> {
        let source = try read(.lists)
        let lists = source.snapshot.lists.unique(by: \.id).filter {
            !policy.isExcluded($0) && (includeAll || policy.allows($0))
        }
        return source.output(lists)
    }

    func groups() throws -> SmithPage<RemindersOutcomeExtras, ReminderGroupRecord> {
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

    /// Smart Lists with their readable filter summary; the raw filter encoding stays internal.
    func smartLists() throws -> SmithPage<RemindersOutcomeExtras, ReminderSmartListRecord> {
        let source = try read(.smartLists)
        let rows = source.snapshot.smartLists.unique(by: \.id).map { row in
            ReminderSmartListRecord(
                id: row.id, title: row.title, kind: row.kind, smartListType: row.smartListType,
                account: row.account, color: row.color, emblem: row.emblem, pinned: row.pinned == true,
                filterEncoding: nil, filterSummary: row.filterSummary
            )
        }
        return source.output(rows)
    }

    /// Templates with their saved Sections and item titles, so a Template can be inspected before `apply`.
    func templates() throws -> SmithPage<RemindersOutcomeExtras, ReminderTemplateRecord> {
        let source = try read(.templates)
        return source.output(source.snapshot.templates.unique(by: \.id))
    }

    public func sharees(
        list: String,
        account: String? = nil
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderShareeRecord> {
        let source = try read(.sharees)
        let target = try policy.resolve(list, account: account, in: source.snapshot.lists.unique(by: \.id))
        return source.output((source.snapshot.sharees[target.id] ?? []).unique(by: \.id))
    }

    public func deleted(
        limit: Int? = nil,
        cursor: String? = nil
    ) throws -> SmithPage<RemindersOutcomeExtras, DeletedReminderRecord> {
        guard (permissions?().reminders ?? CobbleRemindersDomain.authorizationStatus()) == .granted else {
            throw Self.remindersRequired()
        }
        let fetch = fetchDeleted
        let records = try actor.performBlocking { try fetch() }
        let visible = records.filter(policy.allowsDeleted)
        let (page, next) = try Self.paginate(visible, id: \.id, limit: limit, cursor: cursor)
        return SmithPage(
            outcome: SmithOutcome(nextCursor: next),
            extras: RemindersOutcomeExtras(fidelity: .reminderKitDeleted), results: page
        )
    }

    /// Default and maximum page sizes for paged Reminders reads.
    static let defaultLimit = 25
    static let maxLimit = 500

    /// Pages `items` after the cursor item's identifier, returning the next cursor when more remain.
    static func paginate<Item>(
        _ items: [Item], id: KeyPath<Item, String>, limit: Int?, cursor: String?
    ) throws -> ([Item], String?) {
        let limit = limit ?? defaultLimit
        guard (1...maxLimit).contains(limit) else {
            throw RemindersChecks.usage("invalid_limit", "Limit must be between 1 and \(maxLimit).")
        }
        let remaining: ArraySlice<Item>
        if let cursor {
            guard let index = items.firstIndex(where: { $0[keyPath: id] == cursor }) else {
                throw RemindersChecks.usage("invalid_cursor", "Cursor is outside the current result set.")
            }
            remaining = items.suffix(from: index + 1)
        } else {
            remaining = items[...]
        }
        let page = Array(remaining.prefix(limit))
        return (page, remaining.count > page.count ? page.last?[keyPath: id] : nil)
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

    static func remindersRequired() -> SmithError {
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

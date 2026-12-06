import Foundation
import SmithCore

struct RemindersReadExecutor {
    let actor: RemindersSerialActor
    let directory: URL
    let dates: RemindersReadDates
    let policy: RemindersAccessPolicy
    let permissions: (@Sendable () -> (fullDiskAccess: TCCGrantState, reminders: RemindersAccessStatus))?
    let fallbackReader: (any RemindersEventKitFallbackReading)?
    let deletedReader: (any RemindersDeletedReading)?

    func reminders(
        _ command: String, options: RemindersReadOptions, window: RemindersWindowEvaluator? = nil,
        query: String? = nil, identifier: String? = nil
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        // Parse the identifier first so the SQLite read hydrates only the Reminders it can match.
        let target = try identifier.map(RemindersIdentifier.Query.init)
        // Hidden Lists are dropped before the target is resolved, so only the one visible match is hydrated.
        let visibleList: ((ReminderListRecord) -> Bool)? = options.list == nil
            ? { [policy] in Self.isInScope($0, options: options, policy: policy) } : nil
        let source = try read(.reminders, includeCompleted: options.includeCompleted || identifier != nil,
                              window: window, target: target, visibleList: visibleList)
        let lists = try scopedLists(source.snapshot.lists, options: options)
        let listIDs = Set(lists.map(\.id))
        let visible = source.snapshot.reminders.filter { listIDs.contains($0.listId) }.unique(by: \.id)
        if let identifier {
            let candidates = visible.map { SmithCandidate(id: $0.id, displayName: $0.title) }
            let uuid = try RemindersIdentifier.resolveTarget(identifier, candidates: candidates)
            return output(
                visible.filter { $0.id == uuid }, source: source, options: options,
                children: openChildren(visible)
            )
        }

        var matches = visible.filter { record in
            matchesOptions(record, options: options) && (query.map { matchesQuery($0, record: record) } ?? true)
        }
        if let window {
            let dated = matches.compactMap { record in window.matchingDate(record).map { (record, $0) } }
            matches = dated.sorted { ($0.1, $0.0.id) < ($1.1, $1.0.id) }.map(\.0)
        }
        if command == "list" || window != nil {
            let matching = Set(matches.map(\.id))
            matches.removeAll { record in
                guard let parent = record.parentId else { return false }
                return record.completed == true ? false : matching.contains(parent)
            }
        }
        let (page, cursor) = try paginate(matches, options: options, export: command == "export")
        return output(
            page, source: source, options: options, children: openChildren(visible),
            cursor: cursor, window: window?.bounds
        )
    }

    func lists(includeAll: Bool) throws -> SmithPage<RemindersOutcomeExtras, ReminderListRecord> {
        let source = try read(.lists)
        let lists = source.snapshot.lists.unique(by: \.id).filter {
            !policy.isExcluded($0) && (includeAll || policy.allows($0))
        }
        return source.output(lists)
    }

    func groups() throws -> SmithPage<RemindersOutcomeExtras, ReminderGroupRecord> {
        let source = try read(.lists, sqliteOnly: true)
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

    func sections(list: String, account: String?) throws -> SmithPage<RemindersOutcomeExtras, ReminderSectionSummary> {
        let source = try read(.lists, sqliteOnly: true)
        let target = try policy.resolve(list, account: account, in: source.snapshot.lists.unique(by: \.id))
        return source.output(target.sections ?? [])
    }

    func tags() throws -> SmithPage<RemindersOutcomeExtras, ReminderTagRecord> {
        let source = try read(.reminders, sqliteOnly: true)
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

    func smartLists(view: OutputView = .summary) throws -> SmithPage<RemindersOutcomeExtras, ReminderSmartListRecord> {
        let source = try read(.smartLists, sqliteOnly: true)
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

    func templates(view: OutputView = .summary) throws -> SmithPage<RemindersOutcomeExtras, ReminderTemplateRecord> {
        let source = try read(.templates, sqliteOnly: true)
        let rows = source.snapshot.templates.unique(by: \.id).map { row in
            guard view == .summary else { return row }
            return ReminderTemplateRecord(
                id: row.id, title: row.title, account: row.account, color: row.color, emblem: row.emblem,
                sectionCount: row.sectionCount, itemCount: row.itemCount, sections: [], itemTitles: []
            )
        }
        return source.output(rows)
    }

    func sharees(list: String, account: String?) throws -> SmithPage<RemindersOutcomeExtras, ReminderShareeRecord> {
        let source = try read(.sharees, sqliteOnly: true)
        let target = try policy.resolve(list, account: account, in: source.snapshot.lists.unique(by: \.id))
        return source.output((source.snapshot.sharees[target.id] ?? []).unique(by: \.id))
    }

    func deleted() throws -> SmithPage<RemindersOutcomeExtras, DeletedReminderRecord> {
        guard (permissions?().reminders ?? CobbleRemindersDomain.authorizationStatus()) == .granted else {
            throw Self.remindersRequired()
        }
        let reader = deletedReader
        let records = try actor.performBlocking {
            try (reader ?? LiveDeletedRemindersReader()).fetchDeletedReminders()
        }
        let visible = records.filter(policy.allowsDeleted)
        return SmithPage(extras: RemindersOutcomeExtras(fidelity: .reminderKitDeleted), results: visible)
    }

    func export(format: String, options: RemindersReadOptions) throws -> RemindersExportOutput {
        let format = format.lowercased()
        guard format == "json" || format == "csv" else {
            throw SmithError(code: "invalid_format", message: "Export format must be json or csv.",
                              exitCode: .usageError)
        }
        let page = try reminders("export", options: options)
        return .init(format: format, page: page, csvText: format == "csv" ? Self.csv(page.results) : nil)
    }

    private func read(
        _ content: RemindersSQLiteReader.Content, sqliteOnly: Bool = false, includeCompleted: Bool = false,
        window: RemindersWindowEvaluator? = nil, target: RemindersIdentifier.Query? = nil,
        visibleList: ((ReminderListRecord) -> Bool)? = nil
    ) throws -> RemindersReadSource {
        let grants = permissions?()
        let attempted = (grants?.fullDiskAccess ?? .granted) == .granted
            ? sqlite(content, window: window, target: target, visibleList: visibleList) : nil
        if let attempted,
           !attempted.storesRead.isEmpty || (attempted.directoryReadable && attempted.storesSkipped.isEmpty) {
            return attempted
        }
        if let nonAccessError = attempted?.firstError,
           (nonAccessError as? SmithError)?.code != "reminders_store_access_denied" {
            throw nonAccessError
        }
        guard (grants?.reminders ?? CobbleRemindersDomain.authorizationStatus()) == .granted else {
            throw Self.remindersRequired()
        }
        let remediation = "Grant Full Disk Access to Cobblesmith.app in System Settings and retry."
        guard !sqliteOnly else {
            throw SmithError(
                code: "full_disk_access_required", message: "This command requires the Reminders SQLite stores.",
                exitCode: .permissionOrGuardBlocked, missingPermission: "full_disk_access", remediation: remediation
            )
        }
        let dates = dates
        let fallback = fallbackReader
        let snapshot: RemindersReadSnapshot = try actor.performBlocking {
            if let reader = fallback {
                let lists = try reader.fetchLists()
                let records = content == .reminders ? try reader.fetchReminders(includeCompleted: includeCompleted) : []
                return .init(lists: lists, reminders: records)
            }
            return try LimitedEventKitReader(dates: dates).snapshot(
                includeCompleted: includeCompleted || content == .lists
            )
        }
        let warning = "Reminders stores unavailable. EventKit returned limited fields. \(remediation)"
        return RemindersReadSource(
            snapshot: snapshot, fidelity: .eventKitLimited, storesSkipped: attempted?.storesSkipped ?? [],
            warnings: (attempted?.warnings ?? []) + [warning]
        )
    }

    private func sqlite(
        _ content: RemindersSQLiteReader.Content, window: RemindersWindowEvaluator?,
        target: RemindersIdentifier.Query?, visibleList: ((ReminderListRecord) -> Bool)?
    ) -> RemindersReadSource {
        var source = RemindersReadSource(snapshot: .init(), fidelity: .sqliteFull)
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return source
        }
        source.directoryReadable = true
        let stores = files.filter { $0.hasPrefix("Data-") && $0.hasSuffix(".sqlite") }.sorted()
        for store in stores {
            do {
                let reader = RemindersSQLiteReader(url: directory.appendingPathComponent(store), dates: dates)
                source.snapshot.merge(try reader.read(
                    content, window: window, target: target, visibleList: visibleList
                ))
                source.storesRead.append(store)
            } catch {
                if source.firstError == nil { source.firstError = error }
                source.storesSkipped.append(store)
                source.warnings.append("Could not read Reminders store \(store).")
            }
        }
        return source
    }

    private static func remindersRequired() -> SmithError {
        SmithError(
            code: "reminders_permission_required", message: "Reminders Full Access is required.",
            exitCode: .permissionOrGuardBlocked, missingPermission: "reminders",
            remediation: "Run cobble authorize in an interactive terminal and grant Reminders Full Access."
        )
    }
}

extension RemindersReadExecutor {
    private func scopedLists(
        _ lists: [ReminderListRecord], options: RemindersReadOptions
    ) throws -> [ReminderListRecord] {
        let lists = lists.unique(by: \.id)
        if let target = options.list { return [try policy.resolve(target, account: options.account, in: lists)] }
        return lists.filter { Self.isInScope($0, options: options, policy: policy) }
    }

    private static func isInScope(
        _ list: ReminderListRecord, options: RemindersReadOptions, policy: RemindersAccessPolicy
    ) -> Bool {
        !policy.isExcluded(list)
            && (options.allLists || policy.allows(list))
            && RemindersAccessPolicy.matchesAccount(options.account, name: list.account)
    }

    private func matchesOptions(_ record: ReminderRecord, options: RemindersReadOptions) -> Bool {
        if record.completed == true && !options.includeCompleted { return false }
        if options.flaggedOnly && record.flagged != true { return false }
        if let section = options.section {
            guard let actual = record.section,
                  RemindersAccessPolicy.matches(section, title: actual.title, id: actual.id) else { return false }
        }
        if let tag = options.tag {
            let name = tag.hasPrefix("#") ? String(tag.dropFirst()) : tag
            return (record.tags ?? []).contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        return true
    }

    private func matchesQuery(_ query: String, record: ReminderRecord) -> Bool {
        let fields = [record.title, record.notes, record.url].compactMap { $0 }
            + (record.tags ?? []) + (record.richLinks ?? [])
        return fields.contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    private func openChildren(_ records: [ReminderRecord]) -> [String: [ReminderSubtaskSummary]] {
        var children: [String: [ReminderSubtaskSummary]] = [:]
        for record in records where record.completed != true {
            guard let parent = record.parentId else { continue }
            children[parent, default: []].append(.init(
                id: record.id, title: record.title, dueDate: record.dueDate, allDay: record.allDay == true,
                priority: record.priority, flagged: record.flagged == true, tags: record.tags ?? []
            ))
        }
        return children
    }

    private func paginate(
        _ results: [ReminderRecord], options: RemindersReadOptions, export: Bool
    ) throws -> ([ReminderRecord], String?) {
        if export || options.all { return (results, nil) }
        let limit = options.limit ?? 25
        guard limit > 0 else {
            throw SmithError(code: "invalid_limit", message: "Limit must be positive.", exitCode: .usageError)
        }
        let remaining: ArraySlice<ReminderRecord>
        if let cursor = options.cursor {
            guard let index = results.firstIndex(where: { $0.id == cursor }) else {
                throw SmithError(code: "invalid_cursor", message: "Cursor is outside the current result set.",
                                  exitCode: .usageError)
            }
            remaining = results.suffix(from: index + 1)
        } else {
            remaining = results[...]
        }
        let page = Array(remaining.prefix(limit))
        return (page, remaining.count > page.count ? page.last?.id : nil)
    }

    private func output(
        _ page: [ReminderRecord], source: RemindersReadSource, options: RemindersReadOptions,
        children: [String: [ReminderSubtaskSummary]], cursor: String? = nil,
        window: RemindersWindowBounds? = nil
    ) -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        let isSummary = options.view == .summary
        let resolver = !isSummary && page.contains { !($0.attachments ?? []).isEmpty } && source.fidelity == .sqliteFull
            ? RemindersAttachmentResolver(storesDirectory: directory) : nil
        let records = page.map { record in
            let subtasks = children[record.id] ?? []
            if isSummary {
                var projectedNotes: String?
                var notesTruncated = false
                if options.includeNotes, let rawNotes = record.notes {
                    let result = SmithTextTruncation.truncate(rawNotes, maxCharacters: 500)
                    projectedNotes = result.text
                    notesTruncated = result.truncated
                }
                let summarySection = record.section.map { ReminderSectionSummary(id: $0.id, title: $0.title) }
                return ReminderRecord(
                    id: record.id, title: record.title, listId: record.listId, listTitle: record.listTitle,
                    account: record.account, section: summarySection, parentId: record.parentId,
                    parentTitle: record.parentTitle, completed: record.completed == true, dueDate: record.dueDate,
                    allDay: record.allDay == true, priority: record.priority, flagged: record.flagged == true,
                    urgent: record.urgent == true, notes: projectedNotes, notesTruncated: notesTruncated,
                    tags: record.tags ?? [], openSubtaskCount: subtasks.count
                )
            }
            let notes = options.includeNotes ? record.notes : nil
            let attachments = record.attachments ?? []
            return ReminderRecord(
                id: record.id, title: record.title, listId: record.listId, listTitle: record.listTitle,
                account: record.account, section: record.section, parentId: record.parentId,
                parentTitle: record.parentTitle, completed: record.completed == true,
                completionDate: record.completionDate, dueDate: record.dueDate, startDate: record.startDate,
                allDay: record.allDay == true, priority: record.priority, flagged: record.flagged == true,
                urgent: record.urgent == true, notes: notes, notesTruncated: false, url: record.url,
                richLinks: record.richLinks ?? [], tags: record.tags ?? [],
                subtasks: options.includeSubtasks ? subtasks : [], openSubtaskCount: subtasks.count,
                earlyReminders: record.earlyReminders ?? [], alarms: record.alarms ?? [], recurrence: record.recurrence,
                messagingHandles: record.messagingHandles ?? [], assignment: record.assignment,
                attachments: resolver.map { attachments.map($0.verify) } ?? attachments, deepLink: record.deepLink
            )
        }
        return source.output(records, cursor: cursor, window: window)
    }

}

extension RemindersReadExecutor {
    private static func csv(_ records: [ReminderRecord]) -> String {
        let header = "id,title,listId,listTitle,account,completed,dueDate,allDay,priority,flagged,notes,parentId"
        let lines = records.map { record in
            let fields = [
                record.id, record.title, record.listId, record.listTitle, record.account ?? "",
                String(record.completed == true), record.dueDate ?? "", String(record.allDay == true),
                record.priority ?? "", String(record.flagged == true), record.notes ?? "", record.parentId ?? ""
            ]
            return fields.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }.joined(separator: ",")
        }
        return ([header] + lines).joined(separator: "\r\n") + "\r\n"
    }
}

private struct RemindersReadSource {
    var snapshot: RemindersReadSnapshot
    let fidelity: RemindersReadFidelity
    var directoryReadable = false
    var storesRead: [String] = []
    var storesSkipped: [String] = []
    var warnings: [String] = []
    var firstError: (any Error)?

    func output<Item: Codable & Sendable & Equatable>(
        _ results: [Item], cursor: String? = nil, window: RemindersWindowBounds? = nil
    ) -> SmithPage<RemindersOutcomeExtras, Item> {
        SmithPage(
            outcome: SmithOutcome(nextCursor: cursor, warnings: warnings),
            extras: RemindersOutcomeExtras(fidelity: fidelity, storesSkipped: storesSkipped, window: window),
            results: results
        )
    }
}

private extension Array {
    func unique<Key: Hashable>(by key: KeyPath<Element, Key>) -> Self {
        var seen: Set<Key> = []
        return filter { seen.insert($0[keyPath: key]).inserted }
    }
}

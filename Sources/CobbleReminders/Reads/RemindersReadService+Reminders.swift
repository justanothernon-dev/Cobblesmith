import Foundation
import SmithCore

/// Reminder queries: scope, filtering, pagination and projection over the SQLite snapshot.
extension RemindersReadService {
    func reminders(
        _ command: String, options: RemindersReadOptions, window: RemindersWindowEvaluator? = nil,
        query: String? = nil, identifier: String? = nil
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        // Parse the identifier first so the SQLite read hydrates only the Reminders it can match.
        let target = try identifier.map(RemindersIdentifier.Query.init)
        // Hidden Lists are dropped before the target is resolved, so only the one visible match is hydrated.
        let visibleList: ((ReminderListRecord) -> Bool)? = options.list == nil
            ? { [policy] in Self.isInScope($0, options: options, policy: policy) } : nil
        let source = try read(.reminders, window: window, target: target, visibleList: visibleList)
        let lists = try scopedLists(source.snapshot.lists, options: options)
        if let section = options.section { try policy.requireSection(section, in: lists) }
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
            cursor: cursor, window: window
        )
    }

    public func export(
        format: String = "json",
        options: RemindersReadOptions = .init(view: .full)
    ) throws -> RemindersExportOutput {
        let format = format.lowercased()
        guard format == "json" || format == "csv" else {
            throw SmithError(code: "invalid_format", message: "Export format must be json or csv.",
                              exitCode: .usageError)
        }
        let page = try reminders("export", options: options)
        return .init(format: format, page: page, csvText: format == "csv" ? Self.csv(page.results) : nil)
    }

}

extension RemindersReadService {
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
        window: RemindersWindowEvaluator? = nil
    ) -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        let isSummary = options.view == .summary
        let includeSummaryCreationDate = window?.includeCreatedToday == true
        let resolver = !isSummary && page.contains { !($0.attachments ?? []).isEmpty }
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
                    startDate: record.startDate,
                    creationDate: includeSummaryCreationDate ? record.creationDate : nil,
                    allDay: record.allDay == true, priority: record.priority, flagged: record.flagged == true,
                    urgent: record.urgent == true, notes: projectedNotes, notesTruncated: notesTruncated,
                    tags: record.tags ?? [], openSubtaskCount: subtasks.count,
                    earlyReminders: record.earlyReminders ?? []
                )
            }
            let notes = options.includeNotes ? record.notes : nil
            let attachments = record.attachments ?? []
            return ReminderRecord(
                id: record.id, title: record.title, listId: record.listId, listTitle: record.listTitle,
                account: record.account, section: record.section, parentId: record.parentId,
                parentTitle: record.parentTitle, completed: record.completed == true,
                completionDate: record.completionDate, dueDate: record.dueDate, startDate: record.startDate,
                creationDate: record.creationDate,
                allDay: record.allDay == true, priority: record.priority, flagged: record.flagged == true,
                urgent: record.urgent == true, notes: notes, notesTruncated: false, url: record.url,
                richLinks: record.richLinks ?? [], tags: record.tags ?? [],
                subtasks: options.includeSubtasks ? subtasks : [], openSubtaskCount: subtasks.count,
                earlyReminders: record.earlyReminders ?? [], alarms: record.alarms ?? [], recurrence: record.recurrence,
                messagingHandles: record.messagingHandles ?? [], assignment: record.assignment,
                attachments: resolver.map { attachments.map($0.verify) } ?? attachments, deepLink: record.deepLink
            )
        }
        return source.output(records, cursor: cursor, window: window?.bounds)
    }

}

extension RemindersReadService {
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

import Foundation
import SmithCore

/// Reminder queries: scope, filtering, pagination and projection over the SQLite snapshot.
extension RemindersReadService {
    /// `cobble reminders get`: one Reminder with full notes, every Subtask, `creationDate`, and disk-verified
    /// attachment paths.
    public func get(id identifier: String) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        // Parse the identifier first so the SQLite read hydrates only the Reminders it can match.
        let target = try RemindersIdentifier.Query(identifier)
        let options = RemindersReadOptions(state: .all)
        // Hidden Lists are dropped before the target is resolved, so only the one visible match is hydrated.
        let source = try read(.reminders, target: target, visibleList: { [policy] in
            Self.isInScope($0, options: options, policy: policy)
        })
        let visible = try visibleReminders(source, options: options)
        let candidates = visible.map { SmithCandidate(id: $0.id, displayName: $0.title) }
        let uuid = try RemindersIdentifier.resolveTarget(identifier, candidates: candidates)
        let children = subtasks(visible, includeCompleted: true)
        let records = visible.filter { $0.id == uuid }.map { full($0, subtasks: children[$0.id] ?? []) }
        return source.output(records)
    }

    func reminders(
        options: RemindersReadOptions, window: RemindersWindowEvaluator?
    ) throws -> SmithPage<RemindersOutcomeExtras, ReminderRecord> {
        let visibleList: ((ReminderListRecord) -> Bool)? = options.list == nil
            ? { [policy] in Self.isInScope($0, options: options, policy: policy) } : nil
        // With --parent the parent may sit outside the window, so read unfiltered and apply the window in memory.
        let source = try read(.reminders, window: options.parent == nil ? window : nil, visibleList: visibleList)
        let visible = try visibleReminders(source, options: options)
        let parent = try options.parent.map { raw in
            try RemindersIdentifier.resolveTarget(
                raw, candidates: visible.map { SmithCandidate(id: $0.id, displayName: $0.title) }
            )
        }
        var matches = visible.filter { record in
            matchesOptions(record, options: options)
                && (parent.map { record.parentId == $0 } ?? true)
                && (options.query.map { matchesQuery($0, record: record) } ?? true)
        }
        if let window {
            let dated = matches.compactMap { record in window.matchingDate(record).map { (record, $0) } }
            matches = dated.sorted { ($0.1, $0.0.id) < ($1.1, $1.0.id) }.map(\.0)
        }
        // An open Subtask whose parent also matches rides inline on that parent instead of repeating as a row.
        let matching = Set(matches.map(\.id))
        matches.removeAll { record in
            guard let parent = record.parentId else { return false }
            return record.completed == true ? false : matching.contains(parent)
        }
        let (page, cursor) = try Self.paginate(matches, id: \.id, limit: options.limit, cursor: options.cursor)
        let children = subtasks(visible, includeCompleted: false)
        let includeCreationDate = window?.includeCreatedToday == true
        let records = page.map { compact($0, subtasks: children[$0.id] ?? [], creationDate: includeCreationDate) }
        return source.output(records, cursor: cursor, window: window?.bounds)
    }
}

extension RemindersReadService {
    private func visibleReminders(
        _ source: RemindersReadSource, options: RemindersReadOptions
    ) throws -> [ReminderRecord] {
        let lists = try scopedLists(source.snapshot.lists, options: options)
        if let section = options.section { try policy.requireSection(section, in: lists) }
        let listIDs = Set(lists.map(\.id))
        return source.snapshot.reminders.filter { listIDs.contains($0.listId) }.unique(by: \.id)
    }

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
        switch options.state {
        case .open where record.completed == true: return false
        case .completed where record.completed != true: return false
        default: break
        }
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

    private func subtasks(
        _ records: [ReminderRecord], includeCompleted: Bool
    ) -> [String: [ReminderSubtaskSummary]] {
        var children: [String: [ReminderSubtaskSummary]] = [:]
        for record in records where includeCompleted || record.completed != true {
            guard let parent = record.parentId else { continue }
            children[parent, default: []].append(.init(
                id: record.id, title: record.title, completed: record.completed == true, dueDate: record.dueDate,
                allDay: record.allDay == true, priority: record.priority, flagged: record.flagged == true,
                tags: record.tags ?? []
            ))
        }
        return children
    }

    /// The `list` shape: notes bounded at 500 characters, open Subtasks inline, no attachment disk checks.
    private func compact(
        _ record: ReminderRecord, subtasks: [ReminderSubtaskSummary], creationDate: Bool
    ) -> ReminderRecord {
        let notes = record.notes.map { SmithTextTruncation.truncate($0, maxCharacters: 500) }
        return ReminderRecord(
            id: record.id, title: record.title, listId: record.listId, listTitle: record.listTitle,
            account: record.account, section: record.section.map { .init(id: $0.id, title: $0.title) },
            parentId: record.parentId, parentTitle: record.parentTitle, completed: record.completed == true,
            completionDate: record.completionDate, dueDate: record.dueDate, startDate: record.startDate,
            creationDate: creationDate ? record.creationDate : nil, allDay: record.allDay == true,
            priority: record.priority, flagged: record.flagged == true, urgent: record.urgent == true,
            notes: notes?.text, notesTruncated: notes?.truncated == true, tags: record.tags ?? [],
            subtasks: subtasks, earlyReminders: record.earlyReminders ?? [], recurrence: record.recurrence
        )
    }

    /// The `get` shape: every field, with the Section's owning list left to the Reminder's own `listId`.
    private func full(_ record: ReminderRecord, subtasks: [ReminderSubtaskSummary]) -> ReminderRecord {
        let attachments = record.attachments ?? []
        let resolver = attachments.isEmpty ? nil : RemindersAttachmentResolver(storesDirectory: directory)
        return ReminderRecord(
            id: record.id, title: record.title, listId: record.listId, listTitle: record.listTitle,
            account: record.account, section: record.section.map { .init(id: $0.id, title: $0.title) },
            parentId: record.parentId, parentTitle: record.parentTitle, completed: record.completed == true,
            completionDate: record.completionDate, dueDate: record.dueDate, startDate: record.startDate,
            creationDate: record.creationDate, allDay: record.allDay == true, priority: record.priority,
            flagged: record.flagged == true, urgent: record.urgent == true, notes: record.notes, url: record.url,
            richLinks: record.richLinks ?? [], tags: record.tags ?? [], subtasks: subtasks,
            earlyReminders: record.earlyReminders ?? [], alarms: record.alarms ?? [], recurrence: record.recurrence,
            messagingHandles: record.messagingHandles ?? [], assignment: record.assignment,
            attachments: resolver.map { attachments.map($0.verify) } ?? attachments
        )
    }
}

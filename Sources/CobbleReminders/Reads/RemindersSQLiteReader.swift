import Foundation
import SmithSQLite

struct RemindersReadSnapshot {
    var lists: [ReminderListRecord] = []
    var reminders: [ReminderRecord] = []
    var groups: [ReminderGroupRecord] = []
    var smartLists: [ReminderSmartListRecord] = []
    var templates: [ReminderTemplateRecord] = []
    var sharees: [String: [ReminderShareeRecord]] = [:]

    mutating func merge(_ other: Self) {
        lists.append(contentsOf: other.lists)
        reminders.append(contentsOf: other.reminders)
        groups.append(contentsOf: other.groups)
        smartLists.append(contentsOf: other.smartLists)
        templates.append(contentsOf: other.templates)
        sharees.merge(other.sharees, uniquingKeysWith: +)
    }
}

struct RemindersSQLiteReader {
    enum Content {
        case reminders, lists, smartLists, templates, sharees
    }

    private let url: URL
    private let dates: RemindersReadDates
    private let trace: ((String) -> Void)?

    init(url: URL, dates: RemindersReadDates, trace: ((String) -> Void)? = nil) {
        self.url = url
        self.dates = dates
        self.trace = trace
    }

    /// With a `target`, reads only the Reminders it identifies. `visibleList`, when given, drops matches in
    /// hidden Lists before resolving the target, so only a single visible match is hydrated in full;
    /// several visible matches come back as identifier-and-title records for the caller to report as ambiguous.
    func read(
        _ content: Content, window: RemindersWindowEvaluator?, target: RemindersIdentifier.Query? = nil,
        visibleList: ((ReminderListRecord) -> Bool)? = nil
    ) throws -> RemindersReadSnapshot {
        try RemindersSQLiteDatabase.withSnapshot(url: url, trace: trace) { database in
            if content == .reminders, window == nil, let target {
                return try readTarget(target, visibleList: visibleList, database: database)
            }
            return try read(content, window: window, database: database)
        }
    }

    private func read(
        _ content: Content, window: RemindersWindowEvaluator?, database: RemindersSQLiteDatabase
    ) throws -> RemindersReadSnapshot {
        let entities = try database.entityIDs()
        let lists = try database.rows("ZREMCDBASELIST", fields: Self.listFields, required: true)
        let reminders = try database.rows("ZREMCDREMINDER", fields: reminderFields(content), required: true)
        let sections = try database.rows(
            "ZREMCDBASESECTION", fields: Self.sectionFields, orderBy: ["ZCREATIONDATE", "Z_PK"]
        )
        let objects = try loadObjects(content, database: database)
        let containers = RemindersSQLiteContainers(
            lists: lists, sections: sections, entities: entities, objects: objects, reminders: reminders
        )
        var snapshot = RemindersReadSnapshot(lists: containers.lists(), groups: containers.groups())
        switch content {
        case .reminders:
            let metadata = try RemindersSQLiteMetadata(database: database, objects: objects, entities: entities)
            let included = window.map { candidateKeys(for: $0, reminders: reminders, metadata: metadata) }
            snapshot.reminders = makeRecords(reminders, containers: containers, metadata: metadata, included: included)
        case .smartLists:
            snapshot.smartLists = containers.smartLists()
        case .templates:
            snapshot.templates = try containers.templates(database: database)
        case .sharees:
            snapshot.sharees = containers.sharees()
        case .lists:
            break
        }
        return snapshot
    }

    private func loadObjects(_ content: Content, database: RemindersSQLiteDatabase) throws -> [SmithSQLiteRow] {
        var fields = ["Z_PK", "Z_ENT", "ZNAME", "ZCKIDENTIFIER"]
        if content == .reminders || content == .sharees {
            fields += RemindersSQLiteMetadata.objectFields
        }
        if content == .reminders {
            fields += Self.relationshipColumns
        }
        return try database.rows("ZREMCDOBJECT", fields: fields)
    }

    func reminderFields(_ content: Content) -> [String] {
        let counts = ["Z_PK", "ZLIST", "ZCOMPLETED"]
        guard content == .reminders else { return counts }
        return counts + [
            "ZCKIDENTIFIER", "ZTITLE", "ZNOTES", "ZCOMPLETIONDATE", "ZPRIORITY", "ZFLAGGED",
            "ZISURGENTSTATEENABLEDFORCURRENTUSER", "ZDUEDATE", "ZDISPLAYDATEDATE", "ZTIMEZONE", "ZALLDAY",
            "ZSTARTDATE", "ZCREATIONDATE", "ZPARENTREMINDER", "ZICSURL", "ZDUEDATEDELTAALERTSDATA", "ZCONTACTHANDLES"
        ]
    }

    func makeRecords(
        _ rows: [SmithSQLiteRow], containers: RemindersSQLiteContainers, metadata: RemindersSQLiteMetadata,
        included: Set<Int64>?
    ) -> [ReminderRecord] {
        if included?.isEmpty == true { return [] }
        let parents = rows.indexedByKey()
        let lists = containers.listsByKey
        let memberships = containers.memberships()
        let selected = included.map { keys in rows.filter { $0.key.map(keys.contains) == true } } ?? rows
        let byList = Dictionary(grouping: selected) { $0.int64("ZLIST") }
        return containers.listRows.flatMap { row -> [ReminderRecord] in
            guard let list = row.key.flatMap({ lists[$0] }) else { return [] }
            let order = row.json("ZREMINDERIDSMERGEABLEORDERING_V2_JSON", as: [String].self) ?? []
            let ranks = Dictionary(order.enumerated().compactMap { index, value in
                RemindersIdentifier.normalizeUUID(value).map { ($0, index) }
            }, uniquingKeysWith: { first, _ in first })
            return (byList[row.key] ?? []).sorted { left, right in
                let leftRank = left.uuid.flatMap { ranks[$0] } ?? Int.max
                let rightRank = right.uuid.flatMap { ranks[$0] } ?? Int.max
                return (leftRank, left.key ?? 0) < (rightRank, right.key ?? 0)
            }.compactMap { reminder in
                makeRecord(reminder, list: list, parents: parents, memberships: memberships, metadata: metadata)
            }
        }
    }

    private func candidateKeys(
        for window: RemindersWindowEvaluator, reminders: [SmithSQLiteRow], metadata: RemindersSQLiteMetadata
    ) -> Set<Int64> {
        let matching = Set(reminders.compactMap { row -> Int64? in
            guard let key = row.key else { return nil }
            let allDay = row.flag("ZALLDAY")
            let dueDate = row.double("ZDUEDATE").flatMap { raw in
                allDay ? dates.allDayDate(raw) : timedDueDate(raw, row: row, hasAbsoluteAlarm:
                    metadata.alarms(key, dates: dates).contains { $0.absoluteDate != nil })
            }
            let startDate = row.double("ZSTARTDATE").flatMap { raw in
                allDay ? dates.allDayDate(raw) : RemindersReadDates.coreDataDate(raw)
            }
            let candidate = RemindersWindowEvaluator.Candidate(
                dueDate: dueDate,
                startDate: startDate,
                creationDate: RemindersReadDates.coreDataDate(row.double("ZCREATIONDATE")),
                earlyReminders: dueDate == nil ? [] : metadata.earlyAlerts(row),
                allDay: allDay,
                completed: row.flag("ZCOMPLETED")
            )
            return window.matchingDate(candidate) != nil ? key : nil
        })

        // Inline open Subtasks are shown on matching parents even when the child's own due date is outside the window.
        return withOpenSubtasks(matching, reminders: reminders)
    }

    private func withOpenSubtasks(_ parents: Set<Int64>, reminders: [SmithSQLiteRow]) -> Set<Int64> {
        let children = reminders.compactMap { row -> Int64? in
            guard !row.flag("ZCOMPLETED"), let parent = row.int64("ZPARENTREMINDER"), parents.contains(parent)
            else { return nil }
            return row.key
        }
        return parents.union(children)
    }

    private func makeRecord(
        _ row: SmithSQLiteRow, list: ReminderListRecord, parents: [Int64: SmithSQLiteRow],
        memberships: [String: ReminderSectionSummary], metadata: RemindersSQLiteMetadata
    ) -> ReminderRecord? {
        guard let uuid = row.uuid, let key = row.key else { return nil }
        let parent = row.int64("ZPARENTREMINDER").flatMap { parents[$0] }
        let allDay = row.flag("ZALLDAY")
        let alarms = metadata.alarms(key, dates: dates)
        return ReminderRecord(
            id: uuid, title: row.string("ZTITLE") ?? "", listId: list.id, listTitle: list.title,
            account: list.account, section: memberships[uuid],
            parentId: parent?.uuid, parentTitle: parent?.string("ZTITLE"),
            completed: row.flag("ZCOMPLETED"), completionDate: dates.display(row.double("ZCOMPLETIONDATE")),
            dueDate: dueDate(row, allDay: allDay, alarms: alarms),
            startDate: dates.display(row.double("ZSTARTDATE"), allDay: allDay),
            creationDate: dates.display(row.double("ZCREATIONDATE")), allDay: allDay,
            priority: RemindersPriority.name(row.int64("ZPRIORITY")), flagged: row.flag("ZFLAGGED"),
            urgent: row.flag("ZISURGENTSTATEENABLEDFORCURRENTUSER"),
            notes: row.string("ZNOTES").flatMap { $0.isEmpty ? nil : $0 },
            url: row.string("ZICSURL"), richLinks: metadata.links(key), tags: metadata.tags(key),
            earlyReminders: metadata.earlyAlerts(row),
            alarms: alarms, recurrence: metadata.recurrence(key, dates: dates),
            messagingHandles: metadata.messagingHandles(row), assignment: metadata.assignment(key),
            attachments: metadata.attachments(key), deepLink: RemindersIdentifier.reminderDeepLink(for: uuid)
        )
    }

    private func dueDate(_ row: SmithSQLiteRow, allDay: Bool, alarms: [ReminderAlarmRecord]) -> String? {
        guard let raw = row.double("ZDUEDATE") else { return nil }
        if allDay { return dates.display(raw, allDay: true) }
        return timedDueDate(raw, row: row, hasAbsoluteAlarm: alarms.contains { $0.absoluteDate != nil })
            .map(RemindersReadDates.timestamp)
    }

    // Floating timed values store wall-clock components in UTC, as observed by remctl (MIT).
    private func timedDueDate(
        _ raw: Double, row: SmithSQLiteRow, hasAbsoluteAlarm: @autoclosure () -> Bool
    ) -> Date? {
        let date = RemindersReadDates.coreDataDate(raw)
        let zone = row.string("ZTIMEZONE")
        let display = row.double("ZDISPLAYDATEDATE")
        guard zone == "" || (display != nil && display != raw), let floating = dates.floatingDate(raw) else {
            return date
        }
        let matchesDisplay = display?.rounded() == floating.timeIntervalSinceReferenceDate.rounded()
        return zone == "" || (matchesDisplay && !hasAbsoluteAlarm()) ? floating : date
    }

    static let relationshipColumns = ["ZREMINDER"] + (1...9).map { "ZREMINDER\($0)" }
    static let sectionFields = ["Z_PK", "ZLIST", "ZTEMPLATE", "ZCKIDENTIFIER", "ZDISPLAYNAME"]
    static let listFields = [
        "Z_PK", "Z_ENT", "ZACCOUNT", "ZNAME", "ZCKIDENTIFIER", "ZISGROUP", "ZPARENTLIST", "ZCOLOR",
        "ZBADGEEMBLEM", "ZISPINNEDBYCURRENTUSER", "ZPINNEDDATE", "ZSHARINGSTATUS", "ZSMARTLISTTYPE", "ZFILTERDATA",
        "ZMEMBERSHIPSOFREMINDERSINSECTIONSASDATA", "ZREMINDERIDSMERGEABLEORDERING_V2_JSON",
        "ZSECTIONIDSORDERINGASDATA", "ZPARENTLIST1", "Z_FOK_PARENTLIST", "Z_FOK_PARENTLIST1", "ZDADISPLAYORDER"
    ]
}

extension Array where Element == SmithSQLiteRow {
    func indexedByKey() -> [Int64: SmithSQLiteRow] {
        Dictionary(uniqueKeysWithValues: compactMap { row in row.key.map { ($0, row) } })
    }
}

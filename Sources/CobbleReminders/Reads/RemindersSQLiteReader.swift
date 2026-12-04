import Foundation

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

    init(url: URL, dates: RemindersReadDates) {
        self.url = url
        self.dates = dates
    }

    func read(
        _ content: Content, window: RemindersWindowEvaluator?, target: RemindersIdentifier.Query? = nil
    ) throws -> RemindersReadSnapshot {
        try RemindersSQLiteDatabase.withSnapshot(url: url) {
            try read(content, window: window, target: target, database: $0)
        }
    }

    private func read(
        _ content: Content, window: RemindersWindowEvaluator?, target: RemindersIdentifier.Query?,
        database: RemindersSQLiteDatabase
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
                ?? target.map { targetKeys($0, reminders: reminders) }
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

    private func loadObjects(_ content: Content, database: RemindersSQLiteDatabase) throws -> [RemindersSQLiteRow] {
        var fields = ["Z_PK", "Z_ENT", "ZNAME", "ZCKIDENTIFIER"]
        if content == .reminders || content == .sharees {
            fields += RemindersSQLiteMetadata.objectFields
        }
        if content == .reminders {
            fields += Self.relationshipColumns
        }
        return try database.rows("ZREMCDOBJECT", fields: fields)
    }

    private func reminderFields(_ content: Content) -> [String] {
        let counts = ["Z_PK", "ZLIST", "ZCOMPLETED"]
        guard content == .reminders else { return counts }
        return counts + [
            "ZCKIDENTIFIER", "ZTITLE", "ZNOTES", "ZCOMPLETIONDATE", "ZPRIORITY", "ZFLAGGED",
            "ZISURGENTSTATEENABLEDFORCURRENTUSER", "ZDUEDATE", "ZDISPLAYDATEDATE", "ZTIMEZONE", "ZALLDAY",
            "ZSTARTDATE", "ZPARENTREMINDER", "ZICSURL", "ZDUEDATEDELTAALERTSDATA", "ZCONTACTHANDLES"
        ]
    }

    private func makeRecords(
        _ rows: [RemindersSQLiteRow], containers: RemindersSQLiteContainers, metadata: RemindersSQLiteMetadata,
        included: Set<Int64>?
    ) -> [ReminderRecord] {
        if included?.isEmpty == true { return [] }
        let parents = rows.indexedByKey()
        let lists = containers.listsByKey
        let memberships = containers.memberships()
        let selected = included.map { keys in rows.filter { $0.key.map(keys.contains) == true } } ?? rows
        let byList = Dictionary(grouping: selected) { $0.integer("ZLIST") }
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
        for window: RemindersWindowEvaluator, reminders: [RemindersSQLiteRow], metadata: RemindersSQLiteMetadata
    ) -> Set<Int64> {
        let matching = Set(reminders.compactMap { row -> Int64? in
            guard let key = row.key, let raw = row.number("ZDUEDATE") else { return nil }
            let allDay = row.flag("ZALLDAY")
            let date = allDay ? dates.allDayDate(raw) : timedDueDate(raw, row: row, hasAbsoluteAlarm:
                metadata.alarms(key, dates: dates).contains { $0.absoluteDate != nil })
            guard let date, window.contains(date, allDay: allDay, completed: row.flag("ZCOMPLETED")) else { return nil }
            return key
        })

        // Inline open Subtasks are shown on matching parents even when the child's own due date is outside the window.
        return withOpenSubtasks(matching, reminders: reminders)
    }

    /// The identified Reminders, picked from lightweight row IDs before any record is hydrated.
    private func targetKeys(_ target: RemindersIdentifier.Query, reminders: [RemindersSQLiteRow]) -> Set<Int64> {
        let matching = Set(reminders.compactMap { row in target.matches(row.uuid) ? row.key : nil })
        return withOpenSubtasks(matching, reminders: reminders)
    }

    private func withOpenSubtasks(_ parents: Set<Int64>, reminders: [RemindersSQLiteRow]) -> Set<Int64> {
        let children = reminders.compactMap { row -> Int64? in
            guard !row.flag("ZCOMPLETED"), let parent = row.integer("ZPARENTREMINDER"), parents.contains(parent)
            else { return nil }
            return row.key
        }
        return parents.union(children)
    }

    private func makeRecord(
        _ row: RemindersSQLiteRow, list: ReminderListRecord, parents: [Int64: RemindersSQLiteRow],
        memberships: [String: ReminderSectionSummary], metadata: RemindersSQLiteMetadata
    ) -> ReminderRecord? {
        guard let uuid = row.uuid, let key = row.key else { return nil }
        let parent = row.integer("ZPARENTREMINDER").flatMap { parents[$0] }
        let allDay = row.flag("ZALLDAY")
        let alarms = metadata.alarms(key, dates: dates)
        return ReminderRecord(
            id: uuid, title: row.text("ZTITLE") ?? "", listId: list.id, listTitle: list.title,
            account: list.account, section: memberships[uuid],
            parentId: parent?.uuid, parentTitle: parent?.text("ZTITLE"),
            completed: row.flag("ZCOMPLETED"), completionDate: dates.display(row.number("ZCOMPLETIONDATE")),
            dueDate: dueDate(row, allDay: allDay, alarms: alarms),
            startDate: dates.display(row.number("ZSTARTDATE"), allDay: allDay), allDay: allDay,
            priority: Self.priority(row.integer("ZPRIORITY")), flagged: row.flag("ZFLAGGED"),
            urgent: row.flag("ZISURGENTSTATEENABLEDFORCURRENTUSER"), notes: row.text("ZNOTES"),
            url: row.text("ZICSURL"), richLinks: metadata.links(key), tags: metadata.tags(key),
            earlyReminders: metadata.earlyAlerts(row),
            alarms: alarms, recurrence: metadata.recurrence(key, dates: dates),
            messagingHandles: metadata.messagingHandles(row), assignment: metadata.assignment(key),
            attachments: metadata.attachments(key), deepLink: RemindersIdentifier.reminderDeepLink(for: uuid)
        )
    }

    private func dueDate(_ row: RemindersSQLiteRow, allDay: Bool, alarms: [ReminderAlarmRecord]) -> String? {
        guard let raw = row.number("ZDUEDATE") else { return nil }
        if allDay { return dates.display(raw, allDay: true) }
        return timedDueDate(raw, row: row, hasAbsoluteAlarm: alarms.contains { $0.absoluteDate != nil })
            .map(RemindersReadDates.timestamp)
    }

    // Floating timed values store wall-clock components in UTC, as observed by remctl (MIT).
    private func timedDueDate(
        _ raw: Double, row: RemindersSQLiteRow, hasAbsoluteAlarm: @autoclosure () -> Bool
    ) -> Date? {
        let date = RemindersReadDates.coreDataDate(raw)
        let zone = row.text("ZTIMEZONE")
        let display = row.number("ZDISPLAYDATEDATE")
        guard zone == "" || (display != nil && display != raw), let floating = dates.floatingDate(raw) else {
            return date
        }
        let matchesDisplay = display?.rounded() == floating.timeIntervalSinceReferenceDate.rounded()
        return zone == "" || (matchesDisplay && !hasAbsoluteAlarm()) ? floating : date
    }

    static func priority(_ value: Int64?) -> String? {
        switch value ?? 0 {
        case 1...4: "high"
        case 5: "medium"
        case 6...9: "low"
        default: nil
        }
    }

    static let relationshipColumns = ["ZREMINDER"] + (1...9).map { "ZREMINDER\($0)" }
    private static let sectionFields = ["Z_PK", "ZLIST", "ZTEMPLATE", "ZCKIDENTIFIER", "ZDISPLAYNAME"]
    private static let listFields = [
        "Z_PK", "Z_ENT", "ZACCOUNT", "ZNAME", "ZCKIDENTIFIER", "ZISGROUP", "ZPARENTLIST", "ZCOLOR",
        "ZBADGEEMBLEM", "ZISPINNEDBYCURRENTUSER", "ZPINNEDDATE", "ZSHARINGSTATUS", "ZSMARTLISTTYPE", "ZFILTERDATA",
        "ZMEMBERSHIPSOFREMINDERSINSECTIONSASDATA", "ZREMINDERIDSMERGEABLEORDERING_V2_JSON",
        "ZSECTIONIDSORDERINGASDATA", "ZPARENTLIST1", "Z_FOK_PARENTLIST", "Z_FOK_PARENTLIST1", "ZDADISPLAYORDER"
    ]
}

extension Array where Element == RemindersSQLiteRow {
    func indexedByKey() -> [Int64: RemindersSQLiteRow] {
        Dictionary(uniqueKeysWithValues: compactMap { row in row.key.map { ($0, row) } })
    }
}

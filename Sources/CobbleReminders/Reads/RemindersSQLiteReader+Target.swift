import Foundation
import SmithSQLite

// `reminders get`: SQL `WHERE` clauses pick the target by identifier, then hydrate only it, its parent's title,
// and its open Subtasks, so a store's other Reminders are never read.
extension RemindersSQLiteReader {
    func readTarget(
        _ target: RemindersIdentifier.Query, visibleList: ((ReminderListRecord) -> Bool)?,
        database: RemindersSQLiteDatabase
    ) throws -> RemindersReadSnapshot {
        let entities = try database.entityIDs()
        let lists = try database.rows("ZREMCDBASELIST", fields: Self.listFields, required: true)
        let sections = try database.rows(
            "ZREMCDBASESECTION", fields: Self.sectionFields, orderBy: ["ZCREATIONDATE", "Z_PK"]
        )
        let accountEntities = entities.filter { $0.value == "REMCDAccount" }.keys.sorted().map(SmithSQLiteValue.integer)
        let accounts = accountEntities.isEmpty ? [] : try database.rows(
            "ZREMCDOBJECT", fields: ["Z_PK", "Z_ENT", "ZNAME", "ZCKIDENTIFIER"],
            filter: "Z_ENT IN (\(RemindersSQLiteDatabase.placeholders(accountEntities.count)))",
            bindings: accountEntities
        )

        let (condition, pattern) = target.exact.map { ("upper(ZCKIDENTIFIER) = ?", $0) }
            ?? ("replace(upper(ZCKIDENTIFIER), '-', '') LIKE ?", target.prefix + "%")
        let matches = try database.rows(
            "ZREMCDREMINDER", fields: ["Z_PK", "ZCKIDENTIFIER", "ZLIST", "ZTITLE"], filter: condition,
            bindings: [.text(pattern)], required: true
        ).filter { target.matches($0.uuid) }
        let lightweight = RemindersSQLiteContainers(
            lists: lists, sections: sections, entities: entities, objects: accounts, reminders: matches
        )
        var snapshot = RemindersReadSnapshot(lists: lightweight.lists(), groups: lightweight.groups())
        let visible = matches.filter { row in
            guard let visibleList else { return true }
            return row.integer("ZLIST").flatMap { lightweight.listsByKey[$0] }.map(visibleList) ?? false
        }
        guard !visible.isEmpty else { return snapshot }
        if visibleList != nil, visible.count > 1 {
            snapshot.reminders = Self.candidates(visible, lists: lightweight.listsByKey)
            return snapshot
        }

        let keys = visible.compactMap { $0.key }
        let reminders = try hydrate(keys, database: database)
        // The target and its open Subtasks; parent rows only lend their title.
        let hydrated = reminders.filter { row in
            [row.key, row.integer("ZPARENTREMINDER")].contains { $0.map(keys.contains) == true }
        }
        let objects = try ownedObjects(of: hydrated.compactMap { $0.key }, database: database) + accounts
        let containers = RemindersSQLiteContainers(
            lists: lists, sections: sections, entities: entities, objects: objects, reminders: hydrated
        )
        let scope = RemindersSQLiteScope(keys: hydrated.compactMap { $0.key }, uuids: hydrated.compactMap { $0.uuid })
        let metadata = try RemindersSQLiteMetadata(
            database: database, objects: objects, entities: entities, scope: scope
        )
        snapshot.reminders = makeRecords(
            reminders, containers: containers, metadata: metadata, included: Set(scope.keys)
        )
        return snapshot
    }

    /// Identifier-and-title records for an ambiguous target, enough to name the candidates.
    private static func candidates(
        _ rows: [RemindersSQLiteRow], lists: [Int64: ReminderListRecord]
    ) -> [ReminderRecord] {
        rows.compactMap { row in
            guard let uuid = row.uuid, let list = row.integer("ZLIST").flatMap({ lists[$0] }) else { return nil }
            return ReminderRecord(id: uuid, title: row.text("ZTITLE") ?? "", listId: list.id, listTitle: list.title)
        }
    }

    /// Full rows for `keys`, their open Subtasks, and their parents (for the parent title).
    private func hydrate(_ keys: [Int64], database: RemindersSQLiteDatabase) throws -> [RemindersSQLiteRow] {
        let fields = reminderFields(.reminders)
        let keyValues = keys.map(SmithSQLiteValue.integer)
        var rows: [RemindersSQLiteRow] = []
        for key in keyValues {
            rows += try database.rows("ZREMCDREMINDER", fields: fields, filter: "Z_PK = ?", bindings: [key])
        }
        let columns = try database.columns("ZREMCDREMINDER")
        guard columns.contains("ZPARENTREMINDER") else { return rows }
        if columns.contains("ZCOMPLETED") {
            for key in keyValues {
                rows += try database.rows(
                    "ZREMCDREMINDER", fields: fields,
                    filter: "ZPARENTREMINDER = ? AND COALESCE(ZCOMPLETED, 0) = 0", bindings: [key]
                )
            }
        }
        let parents = Set(rows.compactMap { $0.integer("ZPARENTREMINDER") }).subtracting(rows.compactMap { $0.key })
        guard !parents.isEmpty else { return rows }
        return rows + (try database.rows(
            "ZREMCDREMINDER", fields: ["Z_PK", "ZCKIDENTIFIER", "ZTITLE"],
            filter: "Z_PK IN (\(RemindersSQLiteDatabase.placeholders(parents.count)))",
            bindings: parents.sorted().map(SmithSQLiteValue.integer)
        ))
    }

    /// `ZREMCDOBJECT` rows owned by `keys`, plus the triggers, assignees and originators they point at.
    private func ownedObjects(of keys: [Int64], database: RemindersSQLiteDatabase) throws -> [RemindersSQLiteRow] {
        let schema = try database.columns("ZREMCDOBJECT")
        let relationships = Self.relationshipColumns.filter(schema.contains)
        guard !keys.isEmpty, !relationships.isEmpty else { return [] }
        let fields = ["Z_PK", "Z_ENT", "ZNAME", "ZCKIDENTIFIER"] + RemindersSQLiteMetadata.objectFields
            + Self.relationshipColumns
        let keyList = RemindersSQLiteDatabase.placeholders(keys.count)
        let owned = try database.rows(
            "ZREMCDOBJECT", fields: fields,
            filter: relationships.map { "\($0) IN (\(keyList))" }.joined(separator: " OR "),
            bindings: Array(repeating: keys.map(SmithSQLiteValue.integer), count: relationships.count).flatMap { $0 }
        )
        let referenced = Set(owned.flatMap { row in
            ["ZTRIGGER", "ZASSIGNEE", "ZORIGINATOR"].compactMap { row.integer($0) }
        }).subtracting(owned.compactMap { $0.key })
        guard !referenced.isEmpty else { return owned }
        return owned + (try database.rows(
            "ZREMCDOBJECT", fields: fields,
            filter: "Z_PK IN (\(RemindersSQLiteDatabase.placeholders(referenced.count)))",
            bindings: referenced.sorted().map(SmithSQLiteValue.integer)
        ))
    }
}

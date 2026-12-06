import Foundation

struct RemindersSQLiteContainers {
    let listRows: [RemindersSQLiteRow]
    let listsByKey: [Int64: ReminderListRecord]
    private let sections: [RemindersSQLiteRow]
    private let entities: [Int64: String]
    private let objects: [RemindersSQLiteRow]
    private let accounts: [Int64: RemindersSQLiteRow]
    private let groupRows: [Int64: RemindersSQLiteRow]

    init(
        lists: [RemindersSQLiteRow], sections: [RemindersSQLiteRow], entities: [Int64: String],
        objects: [RemindersSQLiteRow], reminders: [RemindersSQLiteRow]
    ) {
        self.sections = sections
        self.entities = entities
        self.objects = objects
        let accounts = objects.filter { $0.entityID.flatMap { entities[$0] } == "REMCDAccount" }.indexedByKey()
        let normalLists = lists.filter { $0.entityID.flatMap { entities[$0] } == "REMCDList" }
        let groupRows = normalLists.filter { $0.flag("ZISGROUP") }.indexedByKey()
        listRows = lists
        let byList = Dictionary(grouping: reminders) { $0.integer("ZLIST") }
        let sectionsByList = Dictionary(grouping: sections) { $0.integer("ZLIST") }
        var records: [Int64: ReminderListRecord] = [:]
        for row in normalLists where !row.flag("ZISGROUP") {
            guard let key = row.key, let uuid = row.uuid else { continue }
            let account = row.integer("ZACCOUNT").flatMap { accounts[$0] }
            let group = (row.integer("ZPARENTLIST").flatMap { groupRows[$0] })
                ?? row.integer("ZPARENTLIST1").flatMap { groupRows[$0] }
            let items = byList[key] ?? []
            let completed = items.count(where: { $0.flag("ZCOMPLETED") })
            let summaries = Self.orderedSections(sectionsByList[key] ?? [], list: row)
            records[key] = ReminderListRecord(
                id: uuid, title: row.text("ZNAME") ?? "", account: account?.text("ZNAME"), accountId: account?.uuid,
                groupId: group?.uuid, groupTitle: group?.text("ZNAME"),
                color: Self.color(row), emblem: row.text("ZBADGEEMBLEM"), pinned: Self.pinned(row),
                shared: row.flag("ZSHARINGSTATUS"), openCount: items.count - completed,
                completedCount: completed, sections: summaries
            )
        }
        self.accounts = accounts
        self.groupRows = groupRows
        listsByKey = records
    }

    func lists() -> [ReminderListRecord] {
        listRows.compactMap { $0.key.flatMap { listsByKey[$0] } }
    }

    func groups() -> [ReminderGroupRecord] {
        let childRows = listRows.filter { row in
            row.key.flatMap { listsByKey[$0] } != nil
        }
        let childrenByParent = Dictionary(grouping: childRows) { row in
            row.integer("ZPARENTLIST") ?? row.integer("ZPARENTLIST1")
        }
        return listRows.compactMap { row in
            guard let key = row.key, groupRows[key] != nil, let uuid = row.uuid else { return nil }
            let account = row.integer("ZACCOUNT").flatMap { accounts[$0] }
            let sortedChildren = (childrenByParent[key] ?? []).sorted(by: Self.precedesInGroup)
            let childRecords = sortedChildren.compactMap { $0.key.flatMap { listsByKey[$0] } }
            return .init(
                id: uuid, title: row.text("ZNAME") ?? "", account: account?.text("ZNAME"),
                accountId: account?.uuid, childListIds: childRecords.map(\.id),
                childListTitles: childRecords.map(\.title)
            )
        }
    }

    private static func precedesInGroup(_ left: RemindersSQLiteRow, _ right: RemindersSQLiteRow) -> Bool {
        let leftOrder = childOrderKey(left)
        let rightOrder = childOrderKey(right)
        if leftOrder != rightOrder { return leftOrder < rightOrder }
        let leftTitle = (left.text("ZNAME") ?? "").lowercased()
        let rightTitle = (right.text("ZNAME") ?? "").lowercased()
        if leftTitle != rightTitle { return leftTitle < rightTitle }
        return (left.key ?? 0) < (right.key ?? 0)
    }

    private static func childOrderKey(_ row: RemindersSQLiteRow) -> Int64 {
        let raw = row.integer("Z_FOK_PARENTLIST") ?? row.integer("Z_FOK_PARENTLIST1")
            ?? row.integer("ZDADISPLAYORDER") ?? 0
        return raw == 0 ? 0 : -raw
    }

    private static func orderedSections(
        _ rows: [RemindersSQLiteRow], list: RemindersSQLiteRow
    ) -> [ReminderSectionSummary] {
        let summaries = rows.compactMap { section($0, listId: list.uuid) }
        let order = list.json("ZSECTIONIDSORDERINGASDATA", as: SectionOrder.self)?.orderedIdentifiers ?? []
        let ids = order.compactMap(RemindersIdentifier.normalizeUUID)
        let indexed = Dictionary(summaries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var used: Set<String> = []
        return ids.compactMap { used.insert($0).inserted ? indexed[$0] : nil }
            + summaries.filter { !used.contains($0.id) }
    }

    private struct SectionOrder: Decodable {
        let orderedIdentifiers: [String]
    }

    private static func section(_ row: RemindersSQLiteRow, listId: String? = nil) -> ReminderSectionSummary? {
        guard let uuid = row.uuid else { return nil }
        return .init(id: uuid, title: row.text("ZDISPLAYNAME") ?? "", listId: listId)
    }

    func memberships() -> [String: ReminderSectionSummary] {
        var result: [String: ReminderSectionSummary] = [:]
        for row in listRows {
            guard let list = row.key.flatMap({ listsByKey[$0] }),
                  let payload = row.json("ZMEMBERSHIPSOFREMINDERSINSECTIONSASDATA", as: Memberships.self)
            else { continue }
            let sections = Dictionary(
                (list.sections ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
            )
            var latest: [String: MembershipEntry] = [:]
            for entry in payload.memberships {
                guard let member = RemindersIdentifier.normalizeUUID(entry.memberID),
                      (entry.modifiedOn ?? 0) >= (latest[member]?.modifiedOn ?? 0) else { continue }
                latest[member] = entry
            }
            for (member, entry) in latest where entry.isObsolete != true {
                if let uuid = entry.groupID.flatMap(RemindersIdentifier.normalizeUUID) {
                    result[member] = sections[uuid]
                }
            }
        }
        return result
    }

    private struct Memberships: Decodable {
        let memberships: [MembershipEntry]
    }

    private struct MembershipEntry: Decodable {
        let memberID: String
        let groupID: String?
        let isObsolete: Bool?
        let modifiedOn: Double?
    }

    func smartLists() -> [ReminderSmartListRecord] {
        listRows.compactMap { row in
            guard row.entityID.flatMap({ entities[$0] }) == "REMCDSmartList", let uuid = row.uuid else { return nil }
            let filter = row.data("ZFILTERDATA").flatMap { try? SmartListFilterCodec.decode($0) }
            let type = row.text("ZSMARTLISTTYPE") ?? "unknown"
            let custom = type == "com.apple.reminders.smartlist.custom" || type == "custom"
            return .init(
                id: uuid, title: row.text("ZNAME") ?? "", kind: custom ? "custom" : "built-in", smartListType: type,
                account: row.integer("ZACCOUNT").flatMap { accounts[$0]?.text("ZNAME") },
                color: Self.color(row), emblem: row.text("ZBADGEEMBLEM"), pinned: Self.pinned(row),
                filterEncoding: filter?.encoding, filterSummary: filter?.summary
            )
        }
    }

    func templates(database: RemindersSQLiteDatabase) throws -> [ReminderTemplateRecord] {
        let rows = try database.rows("ZREMCDTEMPLATE", fields: [
            "Z_PK", "ZCKIDENTIFIER", "ZNAME", "ZACCOUNT", "ZCOLOR", "ZBADGEEMBLEM"
        ])
        let items = try database.rows("ZREMCDSAVEDREMINDER", fields: ["ZTEMPLATE", "ZTITLE"])
        let sectionsByTemplate = Dictionary(grouping: sections) { $0.integer("ZTEMPLATE") }
        let itemsByTemplate = Dictionary(grouping: items) { $0.integer("ZTEMPLATE") }
        return rows.compactMap { row in
            guard let key = row.key, let uuid = row.uuid else { return nil }
            let sections = (sectionsByTemplate[key] ?? []).compactMap { Self.section($0) }
            let items = itemsByTemplate[key] ?? []
            return .init(
                id: uuid, title: row.text("ZNAME") ?? "",
                account: row.integer("ZACCOUNT").flatMap { accounts[$0]?.text("ZNAME") },
                color: Self.color(row), emblem: row.text("ZBADGEEMBLEM"),
                sectionCount: sections.count, itemCount: items.count, sections: sections,
                itemTitles: items.compactMap { $0.text("ZTITLE") }
            )
        }
    }

    func sharees() -> [String: [ReminderShareeRecord]] {
        var result: [String: [ReminderShareeRecord]] = [:]
        for row in objects where row.entityID.flatMap({ entities[$0] }) == "REMCDSharee" {
            guard let list = row.integer("ZLIST").flatMap({ listsByKey[$0] }), let uuid = row.uuid else { continue }
            result[list.id, default: []].append(.init(
                id: uuid, name: Self.shareeName(row), address: row.text("ZADDRESS1"),
                status: row.integer("ZSTATUS").map(Int.init), accessLevel: row.integer("ZACCESSLEVEL").map(Int.init),
                currentUser: row.flag("ZISCURRENTUSER")
            ))
        }
        return result
    }

    static func shareeName(_ row: RemindersSQLiteRow) -> String {
        let name = ["ZFIRSTNAME", "ZLASTNAME"].compactMap { row.text($0) }.joined(separator: " ")
        return row.text("ZDISPLAYNAME") ?? (name.isEmpty ? row.text("ZADDRESS1") ?? "" : name)
    }

    private static func pinned(_ row: RemindersSQLiteRow) -> Bool {
        row.flag("ZISPINNEDBYCURRENTUSER") || (row.number("ZPINNEDDATE") ?? 0) > 0
    }

    private static func color(_ row: RemindersSQLiteRow) -> String? {
        row.text("ZCOLOR") ?? RemindersPropertyArchive(data: row.data("ZCOLOR"))?.color()
    }
}

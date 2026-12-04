import Foundation
import SmithSQLite

/// The Reminders a targeted read hydrates, by row key and identifier.
struct RemindersSQLiteScope {
    let keys: [Int64]
    let uuids: [String]
}

// Interpret reminder-owned Core Data objects by their entity and discovered relationships.
struct RemindersSQLiteMetadata {
    private let objectsByKey: [Int64: RemindersSQLiteRow]
    private let byReminder: [Int64: [String: [RemindersSQLiteRow]]]
    private let labels: [Int64: RemindersSQLiteRow]
    private let deltaAlerts: [String: [RemindersSQLiteRow]]

    /// With a `scope`, reads only the hashtag labels, early alerts and saved attachments of those Reminders;
    /// `objects` must then already be limited to rows they own or reference.
    init(
        database: RemindersSQLiteDatabase, objects: [RemindersSQLiteRow], entities: [Int64: String],
        scope: RemindersSQLiteScope? = nil
    ) throws {
        objectsByKey = objects.indexedByKey()
        let labelKeys = objects.compactMap { $0.integer("ZHASHTAGLABEL") }.map(SmithSQLiteValue.integer)
        labels = try Self.rows(database, "ZREMCDHASHTAGLABEL", fields: ["Z_PK", "ZNAME"],
                               matching: scope.map { _ in [("Z_PK", labelKeys)] }).indexedByKey()
        let alertIDs = scope.map { scope in
            [("upper(ZREMINDERIDENTIFIER)", scope.uuids.map { SmithSQLiteValue.text($0.uppercased()) }),
             ("ZREMINDERIDENTIFIER", scope.uuids.compactMap(Self.uuidBlob).map(SmithSQLiteValue.blob))]
        }
        let alerts = try Self.rows(
            database, "ZREMCDDUEDATEDELTAALERT",
            fields: ["ZREMINDERIDENTIFIER", "ZDUEDATEDELTAUNIT", "ZDUEDATEDELTACOUNT"],
            matching: alertIDs, column: "ZREMINDERIDENTIFIER", orderBy: ["ZSORTORDER", "Z_PK"]
        )
        deltaAlerts = Dictionary(grouping: alerts) { row in
            row.uuid("ZREMINDERIDENTIFIER") ?? Self.binaryUUID(row.data("ZREMINDERIDENTIFIER")) ?? ""
        }
        var related: [Int64: [String: [RemindersSQLiteRow]]] = [:]
        let owned = [
            "REMCDAlarm", "REMCDAssignment", "REMCDHashtag", "REMCDRecurrenceRule", "REMCDURLAttachment",
            "REMCDImageAttachment", "REMCDFileAttachment", "REMCDAudioAttachment"
        ]
        let schema = try database.columns("ZREMCDOBJECT")
        let relationships = RemindersSQLiteReader.relationshipColumns.filter(schema.contains)
        for row in objects {
            guard let name = row.entityID.flatMap({ entities[$0] }), owned.contains(name),
                  let owner = relationships.lazy.compactMap({ row.integer($0) }).first(where: { $0 > 0 })
            else { continue }
            related[owner, default: [:]][name, default: []].append(row)
        }
        let savedAttachments = try Self.rows(
            database, "ZREMCDSAVEDATTACHMENT",
            fields: ["ZREMINDER", "ZATTACHMENTTYPERAWVALUE", "ZFILENAME", "ZUTI", "ZSHA512SUM", "ZFILESIZE"],
            matching: scope.map { [("ZREMINDER", $0.keys.map(SmithSQLiteValue.integer))] }
        )
        for row in savedAttachments {
            guard let owner = row.integer("ZREMINDER") else { continue }
            related[owner, default: [:]]["savedAttachment", default: []].append(row)
        }
        byReminder = related
    }

    func tags(_ key: Int64) -> [String] {
        let names = rows(key, "REMCDHashtag").compactMap { row in
            row.integer("ZHASHTAGLABEL").flatMap { labels[$0]?.text("ZNAME") } ?? row.text("ZNAME")
        }
        return Self.unique(names)
    }

    func links(_ key: Int64) -> [String] {
        Self.unique(rows(key, "REMCDURLAttachment").compactMap { $0.text("ZURL") })
    }

    func attachments(_ key: Int64) -> [ReminderAttachmentRecord] {
        [("REMCDImageAttachment", "image"), ("REMCDFileAttachment", "file"), ("REMCDAudioAttachment", "audio"),
         ("savedAttachment", "file")]
            .flatMap { entity, kind in
                rows(key, entity).map {
                    .init(kind: $0.text("ZATTACHMENTTYPERAWVALUE") ?? kind,
                          filename: $0.text("ZFILENAME"), uti: $0.text("ZUTI"),
                          byteSize: $0.integer("ZFILESIZE"), width: $0.integer("ZWIDTH"),
                          height: $0.integer("ZHEIGHT"), sha512: $0.text("ZSHA512SUM"))
                }
            }
    }

    func recurrence(_ key: Int64, dates: RemindersReadDates) -> ReminderRecurrenceRecord? {
        guard let rule = rows(key, "REMCDRecurrenceRule").first, let frequency = rule.integer("ZFREQUENCY"),
              let name = [0: "daily", 1: "weekly", 2: "monthly", 3: "yearly"][frequency] else { return nil }
        let weekdays = rule.json("ZDAYSOFTHEWEEK", as: [[String: Int]].self) ?? []
        let names = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
        let days = weekdays.compactMap { item -> String? in
            guard let day = item["dayOfTheWeek"], (1...7).contains(day) else { return nil }
            let ordinal = item["weekNumber"] ?? 0
            return (ordinal == 0 ? "" : String(ordinal)) + names[day - 1]
        }
        return .init(
            frequency: name, interval: max(1, Int(rule.integer("ZINTERVAL") ?? 1)), daysOfWeek: days,
            daysOfMonth: rule.json("ZDAYSOFTHEMONTH", as: [Int].self) ?? [],
            monthsOfYear: rule.json("ZMONTHSOFTHEYEAR", as: [Int].self) ?? [],
            setPositions: rule.json("ZSETPOSITIONS", as: [Int].self) ?? [],
            count: rule.integer("ZOCCURRENCECOUNT").flatMap { $0 > 0 ? Int($0) : nil },
            endDate: dates.display(rule.number("ZENDDATE"))
        )
    }

    func earlyAlerts(_ row: RemindersSQLiteRow) -> [ReminderEarlyAlertRecord] {
        let stored = deltaAlerts[row.uuid ?? ""] ?? []
        if !stored.isEmpty {
            return stored.compactMap {
                Self.earlyAlert($0.integer("ZDUEDATEDELTAUNIT"), $0.integer("ZDUEDATEDELTACOUNT"))
            }
        }
        let payload = row.json("ZDUEDATEDELTAALERTSDATA", as: EarlyAlerts.self)
        return payload?.dueDateDeltaAlerts.compactMap {
            Self.earlyAlert($0.dueDateDeltaUnit, $0.dueDateDeltaCount)
        } ?? []
    }

    private struct EarlyAlerts: Decodable {
        let dueDateDeltaAlerts: [EarlyAlert]
    }

    private struct EarlyAlert: Decodable {
        let dueDateDeltaUnit: Int64?
        let dueDateDeltaCount: Int64?
    }

    private static func earlyAlert(_ unit: Int64?, _ count: Int64?) -> ReminderEarlyAlertRecord? {
        let units = [0: "minute", 1: "hour", 2: "day", 3: "week", 4: "month"] as [Int64: String]
        guard let unit, let name = units[unit], let count, count != .min else { return nil }
        let amount = abs(count)
        let label = "\(amount) \(name)\(amount == 1 ? "" : "s") \(count < 0 ? "before" : "after")"
        return .init(unit: name, value: Int(amount), label: label)
    }

    func alarms(_ key: Int64, dates: RemindersReadDates) -> [ReminderAlarmRecord] {
        rows(key, "REMCDAlarm").compactMap { alarm in
            let trigger = alarm.integer("ZTRIGGER").flatMap { objectsByKey[$0] } ?? alarm
            if let latitude = trigger.number("ZLATITUDE"), let longitude = trigger.number("ZLONGITUDE") {
                return .init(kind: "location", locationTitle: trigger.text("ZTITLE"), latitude: latitude,
                             longitude: longitude, radiusMeters: trigger.number("ZRADIUS"),
                             proximity: trigger.integer("ZPROXIMITY") == 2 ? "leaving" : "arriving")
            }
            if let date = absoluteAlarmDate(trigger, dates: dates) {
                return .init(kind: "absolute", absoluteDate: date)
            }
            if let interval = trigger.number("ZTIMEINTERVAL"),
               let seconds = Int(exactly: interval.rounded(.towardZero)) {
                return .init(kind: "relative", relativeOffsetSeconds: seconds)
            }
            return nil
        }
    }

    private func absoluteAlarmDate(_ row: RemindersSQLiteRow, dates: RemindersReadDates) -> String? {
        if let date = dates.display(row.number("ZABSOLUTEDATE")) { return date }
        guard let data = row.data("ZDATECOMPONENTSDATA"),
              let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let year = values["year"] as? Int, let month = values["month"] as? Int,
              let day = values["day"] as? Int else { return nil }
        let zone = (values["timeZone"] as? [String: String])?["identifier"].flatMap(TimeZone.init(identifier:))
        let components = DateComponents(
            timeZone: zone ?? dates.timeZone, year: year, month: month, day: day,
            hour: values["hour"] as? Int ?? 0, minute: values["minute"] as? Int ?? 0,
            second: values["second"] as? Int ?? 0
        )
        return dates.calendar.date(from: components).map(RemindersReadDates.timestamp)
    }

    func assignment(_ key: Int64) -> ReminderAssignmentRecord? {
        guard let assignment = rows(key, "REMCDAssignment").first else { return nil }
        let assignee = assignment.integer("ZASSIGNEE").flatMap { objectsByKey[$0] }
        let originator = assignment.integer("ZORIGINATOR").flatMap { objectsByKey[$0] }
        guard let uuid = assignee?.uuid ?? assignment.uuid("ZCKASSIGNEEIDENTIFIER") else { return nil }
        return .init(
            assigneeId: uuid, assigneeName: assignee.map(RemindersSQLiteContainers.shareeName) ?? "",
            originatorId: originator?.uuid ?? assignment.uuid("ZCKORIGINATORIDENTIFIER"),
            originatorName: originator.map(RemindersSQLiteContainers.shareeName)
        )
    }

    func messagingHandles(_ row: RemindersSQLiteRow) -> [String] {
        guard let archive = RemindersPropertyArchive(data: row.data("ZCONTACTHANDLES")) else { return [] }
        return archive.strings(for: "phones") + archive.strings(for: "emails")
    }

    /// All live rows when `matching` is nil; otherwise only rows where some `expression IN (values)` holds.
    /// A scoped read of a table without `column` (default: the first expression) reads nothing.
    private static func rows(
        _ database: RemindersSQLiteDatabase, _ table: String, fields: [String],
        matching: [(expression: String, values: [SmithSQLiteValue])]?, column: String? = nil,
        orderBy: [String] = ["Z_PK"]
    ) throws -> [RemindersSQLiteRow] {
        guard let matching else { return try database.rows(table, fields: fields, orderBy: orderBy) }
        let terms = matching.filter { !$0.values.isEmpty }
        guard let first = terms.first,
              try database.columns(table).contains(column ?? first.expression) else { return [] }
        let filter = terms.map { "\($0.expression) IN (\(RemindersSQLiteDatabase.placeholders($0.values.count)))" }
            .joined(separator: " OR ")
        return try database.rows(table, fields: fields, filter: filter, bindings: terms.flatMap(\.values),
                                 orderBy: orderBy)
    }

    private static func uuidBlob(_ uuid: String) -> Data? {
        UUID(uuidString: uuid).map { value in withUnsafeBytes(of: value.uuid) { Data($0) } }
    }

    private func rows(_ key: Int64, _ entity: String) -> [RemindersSQLiteRow] {
        byReminder[key]?[entity] ?? []
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func binaryUUID(_ data: Data?) -> String? {
        guard let data, data.count == 16 else { return nil }
        let hex = data.map { String(format: "%02X", $0) }.joined()
        let groups = [8, 4, 4, 4, 12]
        var start = hex.startIndex
        return groups.map { length in
            let end = hex.index(start, offsetBy: length)
            defer { start = end }
            return String(hex[start..<end])
        }.joined(separator: "-")
    }

    static let objectFields = [
        "ZLIST", "ZHASHTAGLABEL", "ZURL", "ZFILENAME", "ZUTI", "ZFILESIZE", "ZWIDTH", "ZHEIGHT", "ZSHA512SUM",
        "ZFREQUENCY", "ZINTERVAL", "ZOCCURRENCECOUNT", "ZENDDATE", "ZDAYSOFTHEWEEK", "ZDAYSOFTHEMONTH",
        "ZMONTHSOFTHEYEAR", "ZSETPOSITIONS", "ZDISPLAYNAME", "ZFIRSTNAME", "ZLASTNAME", "ZADDRESS1",
        "ZSTATUS", "ZACCESSLEVEL", "ZISCURRENTUSER", "ZASSIGNEE", "ZORIGINATOR", "ZCKASSIGNEEIDENTIFIER",
        "ZCKORIGINATORIDENTIFIER", "ZTRIGGER", "ZDATECOMPONENTSDATA", "ZTITLE", "ZTIMEINTERVAL",
        "ZABSOLUTEDATE", "ZLATITUDE", "ZLONGITUDE", "ZRADIUS", "ZPROXIMITY"
    ]
}

// Inspect archives as property lists so no private Objective-C classes are instantiated.
struct RemindersPropertyArchive {
    private let objects: [Any]
    private let root: [String: Any]

    init?(data: Data?) {
        guard let data,
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let xml = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
              let text = String(bytes: xml, encoding: .utf8) else { return nil }
        // Foundation recreates opaque archive UIDs when reading the original XML key.
        let replaced = text.replacingOccurrences(of: "<key>CF$UID</key>", with: "<key>CobbleArchiveUID</key>")
        guard let archive = try? PropertyListSerialization.propertyList(
            from: Data(replaced.utf8), format: nil
        ) as? [String: Any], archive["$archiver"] as? String == "NSKeyedArchiver",
              let objects = archive["$objects"] as? [Any], let top = archive["$top"] as? [String: Any],
              let root = Self.resolve(top["root"], objects: objects) as? [String: Any] else { return nil }
        self.objects = objects
        self.root = root
    }

    func color() -> String? {
        let value = Self.resolve(root["ckSymbolicColorName"], objects: objects)
        if let value = value as? String { return value }
        return Self.resolve((value as? [String: Any])?["NS.string"], objects: objects) as? String
    }

    func data(for key: String) -> Data? {
        if let direct = Self.resolve(root[key], objects: objects) {
            if let data = direct as? Data { return data }
            if let wrapped = (direct as? [String: Any])?["NS.data"],
               let data = Self.resolve(wrapped, objects: objects) as? Data {
                return data
            }
        }
        guard let keys = root["NS.keys"] as? [Any], let values = root["NS.objects"] as? [Any],
              let index = keys.firstIndex(where: { Self.resolve($0, objects: objects) as? String == key }),
              values.indices.contains(index) else { return nil }
        return Self.resolve(values[index], objects: objects) as? Data
    }

    func strings(for key: String) -> [String] {
        let array = Self.resolve(root[key], objects: objects) as? [String: Any]
        return (array?["NS.objects"] as? [Any] ?? []).compactMap {
            Self.resolve($0, objects: objects) as? String
        }
    }

    private static func resolve(_ value: Any?, objects: [Any]) -> Any? {
        guard let index = (value as? [String: Int])?["CobbleArchiveUID"] else { return value }
        return objects.indices.contains(index) ? objects[index] : nil
    }
}

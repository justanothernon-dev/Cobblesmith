import Foundation
import SmithSQLite

/// One `ZCALLRECORD` row before Contact Resolution.
struct CallsRawRow: Sendable {
    let rowPK: Int64
    let uniqueID: String?
    let rawDate: Double
    let duration: Double
    let originated: Int
    let answered: Int
    let address: String?
    let serviceProvider: String?
    let read: Int?
    let hasMessage: Int?
    let callType: Int?
    let name: String?
    let isoCountryCode: String?
    let location: String?
    let originatingDevice: String?
    let junkConfidence: Int?
    let blockedByExtension: String?
    let disconnectedCause: Int?

    /// Trimmed `ZUNIQUE_ID` (uppercased when a UUID) or the local-only `pk-<n>` fallback.
    var canonicalID: String {
        let trimmed = uniqueID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return "pk-\(rowPK)" }
        return UUID(uuidString: trimmed) != nil ? trimmed.uppercased() : trimmed
    }
}

/// A remote participant Handle joined through the discovered `Z_<n>REMOTEPARTICIPANTHANDLES` table.
struct CallsRawHandle: Sendable {
    let value: String
    let normalized: String?
}

/// SQL predicates for one `cobble calls list` query; every value travels as a binding.
struct CallsQuery {
    var clauses: [String] = []
    var bindings: [SmithSQLiteValue] = []

    mutating func add(_ clause: String, _ values: [SmithSQLiteValue] = []) {
        clauses.append(clause)
        bindings += values
    }

    var whereSQL: String { clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ") }
}

/// Reads `ZCALLRECORD` rows and their joined participants inside one WAL snapshot.
struct CallsSQLiteReader {
    let database: SmithSQLiteConnection
    let schema: CallsSchema

    static func stripped(_ expression: String) -> String {
        var sql = "CAST(\(expression) AS TEXT)"
        for character in [" ", "\u{00A0}", "\u{202F}", "-", "(", ")", "."] {
            sql = "REPLACE(\(sql), '\(character)', '')"
        }
        return sql
    }

    private func column(_ name: String, as alias: String? = nil) -> String {
        let label = alias ?? name
        return schema.has(name) ? "c.\(name) AS \(label)" : "NULL AS \(label)"
    }

    private var selectSQL: String {
        let blocked: String
        switch (schema.has("ZBLOCKEDBYEXTENSIONNAME"), schema.has("ZBLOCKEDBYEXTENSION")) {
        case (true, true):
            blocked = "COALESCE(c.ZBLOCKEDBYEXTENSIONNAME, CAST(c.ZBLOCKEDBYEXTENSION AS TEXT)) AS BLOCKED"
        case (true, false): blocked = "c.ZBLOCKEDBYEXTENSIONNAME AS BLOCKED"
        case (false, true): blocked = "CAST(c.ZBLOCKEDBYEXTENSION AS TEXT) AS BLOCKED"
        case (false, false): blocked = "NULL AS BLOCKED"
        }
        let fixed = "c.Z_PK, c.ZUNIQUE_ID, c.ZDATE, c.ZDURATION, c.ZORIGINATED, c.ZANSWERED, c.ZADDRESS, "
            + "c.ZSERVICE_PROVIDER"
        let optional = ["ZREAD", "ZHASMESSAGE", "ZCALLTYPE", "ZNAME", "ZISO_COUNTRY_CODE", "ZLOCATION",
                        "ZORIGINATINGDEVICENAME", "ZJUNKCONFIDENCE", "ZDISCONNECTED_CAUSE"].map { column($0) }
        return "SELECT " + ([fixed] + optional + [blocked]).joined(separator: ", ")
            + " FROM \(CallsSchemaConstants.callTable) c"
    }

    func rows(_ query: CallsQuery, limit: Int) throws -> [CallsRawRow] {
        let sql = selectSQL + query.whereSQL + " ORDER BY COALESCE(c.ZDATE, 0.0) DESC, c.Z_PK DESC LIMIT ?"
        return try database.query(sql, bindings: query.bindings + [.integer(Int64(limit))], map: Self.decode)
    }

    private static func decode(_ row: SmithSQLiteRow) -> CallsRawRow {
        CallsRawRow(
            rowPK: row.int64("Z_PK") ?? 0,
            uniqueID: row.string("ZUNIQUE_ID"),
            rawDate: row.double("ZDATE") ?? 0,
            duration: row.double("ZDURATION") ?? 0,
            originated: row.int("ZORIGINATED") ?? 0,
            answered: row.int("ZANSWERED") ?? 0,
            // Decision Table A: ZADDRESS is TEXT on macOS 27, but UTF-8 BLOB rows decode the same way.
            address: row.data("ZADDRESS").flatMap { String(bytes: $0, encoding: .utf8) },
            serviceProvider: row.string("ZSERVICE_PROVIDER"),
            read: row.int("ZREAD"),
            hasMessage: row.int("ZHASMESSAGE"),
            callType: row.int("ZCALLTYPE"),
            name: row.string("ZNAME"),
            isoCountryCode: row.string("ZISO_COUNTRY_CODE"),
            location: row.string("ZLOCATION"),
            originatingDevice: row.string("ZORIGINATINGDEVICENAME"),
            junkConfidence: row.int("ZJUNKCONFIDENCE"),
            blockedByExtension: row.string("BLOCKED"),
            disconnectedCause: row.int("ZDISCONNECTED_CAUSE")
        )
    }

    /// Remote participant Handles per call, in join order; calls without join rows fall back to `ZADDRESS`.
    func participants(for rowPKs: [Int64]) throws -> [Int64: [CallsRawHandle]] {
        guard let join = schema.join, !rowPKs.isEmpty, schema.handleColumns.contains("ZVALUE") else { return [:] }
        let normalized = schema.handleColumns.contains("ZNORMALIZEDVALUE") ? "h.ZNORMALIZEDVALUE" : "NULL"
        let marks = Array(repeating: "?", count: rowPKs.count).joined(separator: ", ")
        let sql = "SELECT j.\(join.callColumn) AS CALLPK, h.ZVALUE AS VALUE, \(normalized) AS NORMALIZED "
            + "FROM \(join.table) j JOIN \(CallsSchemaConstants.handleTable) h ON h.Z_PK = j.\(join.handleColumn) "
            + "WHERE j.\(join.callColumn) IN (\(marks)) ORDER BY h.Z_PK"
        var result: [Int64: [CallsRawHandle]] = [:]
        try database.forEachRow(sql, bindings: rowPKs.map { .integer($0) }) { row in
            guard let callPK = row.int64("CALLPK"), let value = row.string("VALUE"), !value.isEmpty else { return }
            result[callPK, default: []].append(CallsRawHandle(value: value, normalized: row.string("NORMALIZED")))
        }
        return result
    }

    /// Exact Handle-key match against `ZADDRESS` and joined `ZHANDLE` values, plus an optional escaped LIKE.
    func contactClause(
        keys: [String], fallback: String?, includeAddressFallback: Bool = true
    ) -> (String, [SmithSQLiteValue]) {
        var parts: [String] = []
        var bindings: [SmithSQLiteValue] = []
        if !keys.isEmpty {
            let marks = Array(repeating: "?", count: keys.count).joined(separator: ", ")
            let keyValues = keys.map { SmithSQLiteValue.text($0) }
            func matches(_ expression: String) -> String {
                bindings += keyValues + keyValues
                return "(\(Self.stripped(expression)) IN (\(marks)) OR LOWER(TRIM(CAST(\(expression) AS TEXT))) "
                    + "IN (\(marks)))"
            }
            parts.append(matches("c.ZADDRESS"))
            if let join = schema.join, schema.handleColumns.contains("ZVALUE") {
                var handleMatch = matches("h.ZVALUE")
                if schema.handleColumns.contains("ZNORMALIZEDVALUE") {
                    handleMatch += " OR h.ZNORMALIZEDVALUE IN (\(marks))"
                    bindings += keyValues
                }
                parts.append("EXISTS (SELECT 1 FROM \(join.table) j JOIN \(CallsSchemaConstants.handleTable) h "
                    + "ON h.Z_PK = j.\(join.handleColumn) WHERE j.\(join.callColumn) = c.Z_PK AND (\(handleMatch)))")
            }
        }
        if let fallback {
            let pattern = SmithSQLiteValue.text("%" + Self.escapeLike(fallback) + "%")
            if schema.has("ZNAME") {
                parts.append("c.ZNAME LIKE ? ESCAPE '\\'")
                bindings.append(pattern)
            }
            // Unique Contacts matches restrict Handle matching to that entry; raw address LIKE is fallback-only.
            if includeAddressFallback {
                parts.append("CAST(c.ZADDRESS AS TEXT) LIKE ? ESCAPE '\\'")
                bindings.append(pattern)
            }
        }
        return ("(" + (parts.isEmpty ? "0" : parts.joined(separator: " OR ")) + ")", bindings)
    }

    static func escapeLike(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}

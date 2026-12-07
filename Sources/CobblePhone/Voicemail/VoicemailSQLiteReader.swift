import Foundation
import SmithCore
import SmithSQLite

/// One `ZSTOREDMESSAGE` row before Contact Resolution; `transcriptBlob` is loaded only when requested.
struct VoicemailRawRow: Sendable {
    let rowPK: Int64
    let recordUUID: Data?
    let from: String?
    let rawDate: Double
    let rawModified: Double?
    let duration: Double
    let isRead: Int?
    let fileType: String?
    let mailboxBucket: Int?
    let provider: String?
    let messageType: Int?
    let recipient: String?
    let transcriptionStatus: Int?
    let transcriptType: String?
    let callUUID: Data?
    let hasTranscript: Bool
    let transcriptBlob: Data?

    /// Uppercase 36-character UUID, or `nil` when `ZRECORDUUID` is not exactly 16 bytes.
    var canonicalID: String? { recordUUID.flatMap(VoicemailSQLiteReader.uuidString) }
}

/// SQL predicates for one Voicemail query; every value travels as a binding.
struct VoicemailQuery {
    var clauses: [String] = ["m.ZDATEDELETED IS NULL"]
    var bindings: [SmithSQLiteValue] = []

    mutating func add(_ clause: String, _ values: [SmithSQLiteValue] = []) {
        clauses.append(clause)
        bindings += values
    }

    var whereSQL: String { " WHERE " + clauses.joined(separator: " AND ") }
}

/// Reads `ZSTOREDMESSAGE` rows inside one WAL snapshot.
struct VoicemailSQLiteReader {
    let database: SmithSQLiteConnection
    let schema: VoicemailSchema

    static func uuidString(_ data: Data) -> String? {
        guard data.count == VoicemailSchemaConstants.recordUUIDByteCount else { return nil }
        let bytes = [UInt8](data)
        let uuid = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return uuid.uuidString.uppercased()
    }

    static func uuidData(_ raw: String) -> Data? {
        guard let uuid = UUID(uuidString: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return withUnsafeBytes(of: uuid.uuid) { Data($0) }
    }

    private func column(_ name: String) -> String {
        schema.has(name) ? "m.\(name) AS \(name)" : "NULL AS \(name)"
    }

    /// Gate rule: `ZTRANSCRIPT` when non-empty, else `ZTRANSCRIPTDATA` only behind a property-list header.
    private var transcriptSQL: (present: String, blob: String) {
        let primary = schema.has("ZTRANSCRIPT") ? "length(m.ZTRANSCRIPT) > 0" : "0"
        var fallback = "0"
        if schema.has("ZTRANSCRIPTDATA") {
            fallback = "(hex(substr(m.ZTRANSCRIPTDATA, 1, 8)) = '\(VoicemailSchemaConstants.binaryPlistHeaderHex)' "
                + "OR hex(substr(m.ZTRANSCRIPTDATA, 1, 5)) = '\(VoicemailSchemaConstants.xmlPlistHeaderHex)')"
        }
        let primaryBlob = schema.has("ZTRANSCRIPT") ? "m.ZTRANSCRIPT" : "NULL"
        let fallbackBlob = schema.has("ZTRANSCRIPTDATA") ? "m.ZTRANSCRIPTDATA" : "NULL"
        return ("CASE WHEN \(primary) THEN 1 WHEN \(fallback) THEN 1 ELSE 0 END",
                "CASE WHEN \(primary) THEN \(primaryBlob) WHEN \(fallback) THEN \(fallbackBlob) ELSE NULL END")
    }

    private func selectSQL(includeTranscript: Bool) -> String {
        let fixed = "m.Z_PK, m.ZRECORDUUID, m.ZFROM, m.ZDATECREATED, m.ZDURATION, m.ZISREAD, m.ZFILETYPE"
        let optional = (VoicemailSchemaConstants.optionalColumns + ["ZPROVIDER", "ZMESSAGETYPE"]).map(column)
        let transcript = transcriptSQL
        let extras = [
            "\(schema.mailboxExpression ?? "NULL") AS BUCKET",
            "\(transcript.present) AS HASTRANSCRIPT",
            "\(includeTranscript ? transcript.blob : "NULL") AS TRANSCRIPTBLOB"
        ]
        return "SELECT " + ([fixed] + optional + extras).joined(separator: ", ")
            + " FROM \(VoicemailSchemaConstants.messageTable) m"
    }

    func rows(_ query: VoicemailQuery, limit: Int, includeTranscript: Bool) throws -> [VoicemailRawRow] {
        let sql = selectSQL(includeTranscript: includeTranscript) + query.whereSQL
            + " ORDER BY COALESCE(m.ZDATECREATED, 0.0) DESC, m.Z_PK DESC LIMIT ?"
        return try database.query(sql, bindings: query.bindings + [.integer(Int64(limit))], map: Self.decode)
    }

    /// Targets one record by its 16 raw UUID bytes; tombstones are excluded by the base query.
    func row(recordUUID: Data, includeTranscript: Bool) throws -> VoicemailRawRow? {
        var query = VoicemailQuery()
        query.add("m.ZRECORDUUID = ?", [.blob(recordUUID)])
        return try rows(query, limit: 1, includeTranscript: includeTranscript).first
    }

    private static func strictBlob(_ row: SmithSQLiteRow, _ column: String) -> Data? {
        guard case let .blob(bytes) = row.value(column) else { return nil }
        return bytes
    }

    private static func decode(_ row: SmithSQLiteRow) -> VoicemailRawRow {
        VoicemailRawRow(
            rowPK: row.int64("Z_PK") ?? 0,
            recordUUID: strictBlob(row, "ZRECORDUUID"),
            from: row.string("ZFROM"),
            rawDate: row.double("ZDATECREATED") ?? 0,
            rawModified: row.double("ZDATEMODIFIED"),
            duration: row.double("ZDURATION") ?? 0,
            isRead: row.int("ZISREAD"),
            fileType: row.string("ZFILETYPE"),
            mailboxBucket: row.int("BUCKET"),
            provider: row.string("ZPROVIDER"),
            messageType: row.int("ZMESSAGETYPE"),
            recipient: row.string("ZRECIPIENT"),
            transcriptionStatus: row.int("ZTRANSCRIPTIONSTATUS"),
            transcriptType: row.string("ZTRANSCRIPTTYPE"),
            callUUID: strictBlob(row, "ZCALLUUID"),
            hasTranscript: (row.int("HASTRANSCRIPT") ?? 0) != 0,
            transcriptBlob: row.data("TRANSCRIPTBLOB")
        )
    }

    /// Exact Handle-key match against `ZFROM`, plus an optional escaped LIKE when no Contacts entry matched.
    func senderClause(
        keys: [String], fallback: String?, includeAddressFallback: Bool = true
    ) -> (String, [SmithSQLiteValue]) {
        var parts: [String] = []
        var bindings: [SmithSQLiteValue] = []
        if !keys.isEmpty {
            let marks = Array(repeating: "?", count: keys.count).joined(separator: ", ")
            let values = keys.map { SmithSQLiteValue.text($0) }
            parts.append("\(CallsSQLiteReader.stripped("m.ZFROM")) IN (\(marks))")
            parts.append("LOWER(TRIM(CAST(m.ZFROM AS TEXT))) IN (\(marks))")
            bindings += values + values
        }
        if let fallback, includeAddressFallback {
            parts.append("CAST(m.ZFROM AS TEXT) LIKE ? ESCAPE '\\'")
            bindings.append(.text("%" + CallsSQLiteReader.escapeLike(fallback) + "%"))
        }
        return ("(" + (parts.isEmpty ? "0" : parts.joined(separator: " OR ")) + ")", bindings)
    }

    func kindClause(_ kind: VoicemailKind) -> (String, [SmithSQLiteValue]) {
        let carrier = VoicemailSchemaConstants.carrierMessageTypes.map(String.init).joined(separator: ", ")
        let audio = VoicemailSchemaConstants.faceTimeAudioMessageTypes.map(String.init).joined(separator: ", ")
        let video = VoicemailSchemaConstants.faceTimeVideoMessageType
        let carrierSQL = "(m.ZPROVIDER = ? AND m.ZMESSAGETYPE IN (\(carrier)))"
        let carrierValue = SmithSQLiteValue.text(VoicemailSchemaConstants.carrierProvider)
        let faceTimeValues = VoicemailSchemaConstants.faceTimeProviders.map(SmithSQLiteValue.text)
        let faceTimeMarks = Array(repeating: "?", count: faceTimeValues.count).joined(separator: ", ")
        switch kind {
        case .carrier: return (carrierSQL, [carrierValue])
        case .facetimeAudio:
            return ("(m.ZPROVIDER IN (\(faceTimeMarks)) AND m.ZMESSAGETYPE IN (\(audio)))", faceTimeValues)
        case .facetimeVideo:
            return ("(m.ZPROVIDER IN (\(faceTimeMarks)) AND m.ZMESSAGETYPE = \(video))", faceTimeValues)
        case .unknown:
            let known = "\(carrierSQL) OR (m.ZPROVIDER IN (\(faceTimeMarks)) "
                + "AND m.ZMESSAGETYPE IN (\(audio), \(video)))"
            return (
                "(m.ZPROVIDER IS NULL OR m.ZMESSAGETYPE IS NULL OR NOT (\(known)))",
                [carrierValue] + faceTimeValues
            )
        }
    }
}

/// Budgeted newest-first scan state for one `cobble voicemail search` call.
struct VoicemailSearchScan {
    struct Match {
        let row: VoicemailRawRow
        let snippet: String?
    }

    let needle: String
    let limit: Int
    let rowBudget: Int
    let decodeBudget: Int
    var matches: [Match] = []
    var scanned = 0
    var decodes = 0
    var malformed = 0
    var corrupt = 0
    var lastScanned: VoicemailRawRow?
    var stoppedEarly = false
    var pageFull = false

    private func range(in text: String?) -> Range<String.Index>? {
        text?.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive])
    }

    /// Scans one row; returns `false` when the page is full or a budget stops the scan before this row.
    mutating func visit(_ row: VoicemailRawRow, displayName: String?) -> Bool {
        guard matches.count < limit else {
            pageFull = true
            return false
        }
        let metadataMatch = range(in: displayName) != nil || range(in: row.from) != nil
        let blob = metadataMatch ? nil : row.transcriptBlob
        guard scanned < rowBudget, blob == nil || decodes < decodeBudget else {
            stoppedEarly = true
            return false
        }
        scanned += 1
        lastScanned = row
        guard let id = row.canonicalID else {
            malformed += 1
            return true
        }
        if metadataMatch {
            matches.append(Match(row: row, snippet: nil))
        } else if let blob {
            decodes += 1
            guard let decoded = try? VoicemailTranscriptDecoder.decode(data: blob, id: id) else {
                corrupt += 1
                return true
            }
            if let found = range(in: decoded.text) {
                matches.append(Match(row: row, snippet: Self.snippet(decoded.text, around: found)))
            }
        }
        return true
    }

    /// Clips to 300 characters, starting shortly before the match when it sits deep inside the transcript.
    static func snippet(_ text: String, around match: Range<String.Index>) -> String {
        let cap = VoicemailSchemaConstants.searchSnippetMaxCharacters
        let lead = text.distance(from: text.startIndex, to: match.lowerBound)
        let start = lead > cap / 2 ? text.index(match.lowerBound, offsetBy: -(cap / 4)) : text.startIndex
        return SmithTextTruncation.truncate(String(text[start...]), maxCharacters: cap).text
    }
}

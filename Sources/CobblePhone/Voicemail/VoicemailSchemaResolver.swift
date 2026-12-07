import Foundation
import SmithSQLite

/// Columns present on `ZSTOREDMESSAGE` in one `FaceTimeMessageStore-local.sqlitedb` snapshot.
public struct VoicemailSchema: Sendable, Equatable {
    public let columns: Set<String>

    public func has(_ column: String) -> Bool { columns.contains(column) }

    /// SQL for the effective mailbox bucket, or `nil` when the store has no mailbox column.
    public var mailboxExpression: String? {
        let legacy = VoicemailSchemaConstants.mailboxColumn
        let current = VoicemailSchemaConstants.mailboxV2Column
        switch (has(legacy), has(current)) {
        case (true, true):
            return "CASE WHEN m.\(current) IS NOT NULL AND m.\(current) >= 0 THEN m.\(current) ELSE m.\(legacy) END"
        case (true, false): return "m.\(legacy)"
        case (false, true): return "m.\(current)"
        case (false, false): return nil
        }
    }

    public var supportsKind: Bool { has("ZPROVIDER") && has("ZMESSAGETYPE") }
}

/// Discovers the Voicemail schema through `pragma_table_info` and fails closed on missing required columns.
public enum VoicemailSchemaResolver {
    public static func resolve(_ database: SmithSQLiteConnection) throws -> VoicemailSchema {
        let table = VoicemailSchemaConstants.messageTable
        guard try database.tables().contains(table) else {
            throw PhoneErrors.voicemailSchemaUnsupported("Voicemail table \(table) is missing.")
        }
        let columns = try database.columns(in: table)
        var missing = VoicemailSchemaConstants.requiredColumns.filter { !columns.contains($0) }
        if VoicemailSchemaConstants.transcriptColumns.allSatisfy({ !columns.contains($0) }) {
            missing.append(VoicemailSchemaConstants.transcriptColumns.joined(separator: " or "))
        }
        guard missing.isEmpty else {
            throw PhoneErrors.voicemailSchemaUnsupported(
                "Voicemail is missing required column(s): \(missing.joined(separator: ", "))."
            )
        }
        return VoicemailSchema(columns: columns)
    }

    /// Fails closed (`unsupported_filter`, exit `2`) when a requested filter needs a column this store lacks.
    public static func validate(_ filter: VoicemailListFilter, schema: VoicemailSchema) throws {
        if filter.mailbox != .all, schema.mailboxExpression == nil {
            throw PhoneErrors.unsupportedFilter(
                "--mailbox \(filter.mailbox.rawValue) needs ZMAILBOXTYPE, which this Voicemail store lacks; "
                    + "pass --mailbox all."
            )
        }
        if filter.kind != nil, !schema.supportsKind {
            throw PhoneErrors.unsupportedFilter(
                "--type needs ZPROVIDER and ZMESSAGETYPE, which this Voicemail store lacks."
            )
        }
        if filter.unreadOnly, !schema.has("ZISREAD") {
            throw PhoneErrors.unsupportedFilter("--unread needs ZISREAD, which this Voicemail store lacks.")
        }
    }
}

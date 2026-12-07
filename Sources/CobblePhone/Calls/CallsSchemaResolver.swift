import Foundation
import SmithSQLite

/// Remote-participant join table discovered by name pattern (`Z_<n>REMOTEPARTICIPANTHANDLES`).
public struct CallsParticipantJoin: Sendable, Equatable {
    public let table: String
    public let callColumn: String
    public let handleColumn: String
}

/// Columns and join layout present in one `CallHistory.storedata` snapshot.
public struct CallsSchema: Sendable, Equatable {
    public let callColumns: Set<String>
    public let handleColumns: Set<String>
    public let join: CallsParticipantJoin?

    public func has(_ column: String) -> Bool { callColumns.contains(column) }
}

/// Discovers the Call History schema through `pragma_table_info` and fails closed on missing required columns.
public enum CallsSchemaResolver {
    public static func resolve(_ database: SmithSQLiteConnection) throws -> CallsSchema {
        let tables = try database.tables()
        guard tables.contains(CallsSchemaConstants.callTable) else {
            throw PhoneErrors.callsSchemaUnsupported("Call History table ZCALLRECORD is missing.")
        }
        let columns = try database.columns(in: CallsSchemaConstants.callTable)
        let missing = CallsSchemaConstants.requiredColumns.filter { !columns.contains($0) }
        guard missing.isEmpty else {
            throw PhoneErrors.callsSchemaUnsupported(
                "Call History is missing required column(s): \(missing.joined(separator: ", "))."
            )
        }
        let handleColumns = tables.contains(CallsSchemaConstants.handleTable)
            ? try database.columns(in: CallsSchemaConstants.handleTable) : []
        let join = handleColumns.contains("Z_PK") ? try discoverJoin(database, tables: tables) : nil
        return CallsSchema(callColumns: columns, handleColumns: handleColumns, join: join)
    }

    private static func discoverJoin(
        _ database: SmithSQLiteConnection, tables: Set<String>
    ) throws -> CallsParticipantJoin? {
        let candidates = tables.filter { name in
            name.hasPrefix("Z_") && name.hasSuffix(CallsSchemaConstants.joinTableSuffix)
                && name.dropFirst(2).dropLast(CallsSchemaConstants.joinTableSuffix.count).allSatisfy(\.isNumber)
        }.sorted()
        for table in candidates {
            let columns = try database.columns(in: table)
            let callColumn = columns.first { $0.hasSuffix(CallsSchemaConstants.joinCallColumnSuffix) }
            let handleColumn = columns.first { $0.hasSuffix(CallsSchemaConstants.joinHandleColumnSuffix) }
            if let callColumn, let handleColumn {
                return CallsParticipantJoin(table: table, callColumn: callColumn, handleColumn: handleColumn)
            }
        }
        return nil
    }
}

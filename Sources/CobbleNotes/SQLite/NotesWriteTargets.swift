import Foundation
import SmithCore
import SmithSQLite

/// Fetch only the named containers and their ancestors. Name/path lookups start from the last
/// component; the reader checks the resulting full path and refuses ambiguous matches.
struct NotesWriteTargets {
    var note: String?
    var folder: String?
    var smoke = false

    func folderFilter(schema: NotesSchema, accounts: [Int64]) -> NotesSQLFragment {
        let allowed = NotesSQLiteReader.inList(accounts)
        var seeds = [NotesSQLFragment]()
        if smoke {
            seeds.append(NotesSQLFragment(sql: "\(schema.sql(.folderTitle, "f")) GLOB ?",
                                          bindings: [.text(SmithSmokePrefix.requiredPrefix + "*")]))
        }
        if let folder { seeds.append(folderSeed(folder, schema: schema)) }
        if let note = note?.trimmingCharacters(in: .whitespacesAndNewlines) {
            let key = schema.notePrimaryKey(coreDataID: note)
            let match = key == nil ? "n.ZIDENTIFIER = ? COLLATE NOCASE" : "n.Z_PK = ?"
            seeds.append(NotesSQLFragment(sql: """
                f.Z_PK IN (SELECT \(schema.sql(.noteFolder, "n")) FROM \(NotesSchema.objectTable) n
                  WHERE n.Z_ENT = \(schema.entity("ICNote")) AND \(schema.sql(.noteAccount, "n")) IN \(allowed)
                    AND \(match))
                """, bindings: [key.map { .integer($0) } ?? .text(note)]))
        }
        guard !seeds.isEmpty else { return NotesSQLFragment(sql: "0") }
        let permitted = "f.Z_ENT = \(schema.entity("ICFolder")) AND \(schema.sql(.folderAccount, "f")) IN \(allowed)"
        return NotesSQLFragment(sql: """
            f.Z_PK IN (WITH RECURSIVE lineage(pk) AS (
                SELECT f.Z_PK FROM \(NotesSchema.objectTable) f
                WHERE \(permitted) AND (\(seeds.map(\.sql).joined(separator: " OR ")))
                UNION
                SELECT \(schema.sql(.folderParent, "f")) FROM \(NotesSchema.objectTable) f JOIN lineage ON f.Z_PK = pk
                WHERE \(permitted)
            ) SELECT pk FROM lineage)
            """, bindings: seeds.flatMap(\.bindings))
    }

    private func folderSeed(_ value: String, schema: NotesSchema) -> NotesSQLFragment {
        if value.hasPrefix("x-coredata://") {
            let prefix = "x-coredata://\(schema.storeUUID)/ICFolder/p"
            let key = value.hasPrefix(prefix) ? Int64(value.dropFirst(prefix.count)) : nil
            return NotesSQLFragment(sql: "f.Z_PK = ?", bindings: [.integer(key ?? -1)])
        }
        let leaf = value.components(separatedBy: "/").last ?? value
        return NotesSQLFragment(sql: """
            (f.ZIDENTIFIER = ? COLLATE NOCASE OR \(schema.sql(.folderTitle, "f")) = ? COLLATE NOCASE
              OR \(schema.sql(.folderTitle, "f")) = ? COLLATE NOCASE)
            """, bindings: [.text(value), .text(leaf), .text(value)])
    }
}

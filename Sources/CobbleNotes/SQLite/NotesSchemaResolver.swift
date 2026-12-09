// Dynamic Core Data schema checks adapted from mattt/TopoText 0.4.1 (MIT License, Copyright 2025 Mattt).
// Modified for Cobblesmith: version-suffixed column names resolved once per snapshot.

import Foundation
import SmithCore
import SmithSQLite

/// One result row copied out of the read snapshot.
struct NotesSQLRow {
    private let values: [String: SmithSQLiteValue]

    init(values: [String: SmithSQLiteValue]) {
        self.values = values
    }

    init(_ row: SmithSQLiteRow) {
        var values: [String: SmithSQLiteValue] = [:]
        for (index, name) in row.columnNames.enumerated() where values[name] == nil {
            values[name] = row.value(at: index)
        }
        self.values = values
    }

    func string(_ column: String) -> String? {
        guard case let .text(text) = values[column] else { return nil }
        return text
    }

    func int64(_ column: String) -> Int64? {
        guard case let .integer(number) = values[column] else { return nil }
        return number
    }

    func double(_ column: String) -> Double? {
        switch values[column] {
        case let .real(number): number
        case let .integer(number): Double(number)
        default: nil
        }
    }

    func bool(_ column: String) -> Bool {
        (double(column) ?? 0) != 0
    }

    func data(_ column: String) -> Data? {
        guard case let .blob(bytes) = values[column] else { return nil }
        return bytes
    }
}

/// The single read snapshot every query of one command runs against.
struct NotesSQLSnapshot {
    let run: (String, [SmithSQLiteValue]) throws -> [NotesSQLRow]

    func query(_ sql: String, _ bindings: [SmithSQLiteValue] = []) throws -> [NotesSQLRow] {
        try run(sql, bindings)
    }
}

/// A SQL condition and the values bound to its placeholders.
struct NotesSQLFragment {
    var sql: String
    var bindings: [SmithSQLiteValue] = []
}

/// A logical `ZICCLOUDSYNCINGOBJECT` column whose stored name carries a version-dependent numeric suffix.
enum NotesColumn: Hashable, CaseIterable {
    case markedForDeletion, accountName, accountType
    case folderTitle, folderAccount, folderParent, folderType, smartQuery
    case noteAccount, noteFolder, noteTitle, snippet, created, modified, locked, pinned, shareData, legacyHTML
    case hasChecklist, needsInitialFetch
    case attachmentNote, attachmentMedia, typeUTI, attachmentTitle, urlString, ocrSummary, handwritingSummary
    case mergeableData
    case inlineNote, inlineTypeUTI, altText, tokenIdentifier
    case mediaFilename, mediaGeneration

    /// Stored names in preference order; the first is the macOS 27 name. Safety columns have exactly one,
    /// because a store holds several `ZACCOUNT*` columns with different meanings.
    static let candidates: [NotesColumn: [String]] = [
        .markedForDeletion: ["ZMARKEDFORDELETION"],
        .accountName: ["ZNAME"],
        .accountType: ["ZACCOUNTTYPE"],
        .folderTitle: ["ZTITLE2", "ZTITLE"],
        .folderAccount: ["ZACCOUNT8"],
        .folderParent: ["ZPARENT"],
        .folderType: ["ZFOLDERTYPE"],
        .smartQuery: ["ZSMARTFOLDERQUERYJSON"],
        .noteAccount: ["ZACCOUNT7"],
        .noteFolder: ["ZFOLDER"],
        .noteTitle: ["ZTITLE1"],
        .snippet: ["ZSNIPPET"],
        .created: ["ZCREATIONDATE3", "ZCREATIONDATE1"],
        .modified: ["ZMODIFICATIONDATE1"],
        .locked: ["ZISPASSWORDPROTECTED"],
        .pinned: ["ZISPINNED"],
        .shareData: ["ZSERVERSHAREDATA"],
        .legacyHTML: ["ZLEGACYNOTEHTMLSTRING"],
        .hasChecklist: ["ZHASCHECKLIST"],
        .needsInitialFetch: ["ZNEEDSINITIALFETCHFROMCLOUD"],
        .attachmentNote: ["ZNOTE"],
        .attachmentMedia: ["ZMEDIA"],
        .typeUTI: ["ZTYPEUTI"],
        .attachmentTitle: ["ZTITLE"],
        .urlString: ["ZURLSTRING"],
        .ocrSummary: ["ZOCRSUMMARY"],
        .handwritingSummary: ["ZHANDWRITINGSUMMARY"],
        .mergeableData: ["ZMERGEABLEDATA1", "ZMERGEABLEDATA"],
        .inlineNote: ["ZNOTE1"],
        .inlineTypeUTI: ["ZTYPEUTI1"],
        .altText: ["ZALTTEXT"],
        .tokenIdentifier: ["ZTOKENCONTENTIDENTIFIER"],
        .mediaFilename: ["ZFILENAME"],
        .mediaGeneration: ["ZGENERATION1", "ZGENERATION"]
    ]

    /// Columns the account, folder, lock and ordering rules cannot work without.
    static let required: [NotesColumn] = [
        .noteAccount, .noteFolder, .folderAccount, .modified, .locked,
        .shareData, .markedForDeletion, .folderType, .smartQuery
    ]
}

/// The store's identity, entity numbers, and resolved column names, read once per snapshot.
struct NotesSchema {
    static let objectTable = "ZICCLOUDSYNCINGOBJECT"
    static let noteDataTable = "ZICNOTEDATA"

    let storeUUID: String
    let entities: [String: Int64]
    let columns: [NotesColumn: String]

    /// The `Z_ENT` of a Core Data entity, or `-1` (matching no row) when the store has none.
    func entity(_ name: String) -> Int64 {
        entities[name] ?? -1
    }

    func has(_ column: NotesColumn) -> Bool {
        columns[column] != nil
    }

    /// `alias.COLUMN`, or `NULL` when this store has no such column.
    func sql(_ column: NotesColumn, _ alias: String) -> String {
        columns[column].map { "\(alias).\($0)" } ?? "NULL"
    }

    /// Condition keeping rows that are not marked for deletion.
    func live(_ alias: String) -> String {
        "COALESCE(\(sql(.markedForDeletion, alias)), 0) = 0"
    }

    /// Condition keeping **Notes** that Notes shows: not deleted, and not an empty placeholder row still
    /// waiting for its first download from iCloud.
    func visibleNote(_ alias: String) -> String {
        "\(live(alias)) AND COALESCE(\(sql(.needsInitialFetch, alias)), 0) = 0"
    }

    func coreDataID(notePrimaryKey: Int64) -> String {
        "x-coredata://\(storeUUID)/ICNote/p\(notePrimaryKey)"
    }

    /// The primary key inside an `x-coredata://<store>/ICNote/p<pk>` identifier of this store.
    func notePrimaryKey(coreDataID: String) -> Int64? {
        let prefix = "x-coredata://\(storeUUID)/ICNote/p".lowercased()
        let lowered = coreDataID.lowercased()
        guard lowered.hasPrefix(prefix) else { return nil }
        return Int64(lowered.dropFirst(prefix.count))
    }
}

enum NotesSchemaResolver {
    static func resolve(_ snapshot: NotesSQLSnapshot) throws -> NotesSchema {
        let stored = try columnNames(of: NotesSchema.objectTable, in: snapshot)
        let noteData = try columnNames(of: NotesSchema.noteDataTable, in: snapshot)
        guard stored.isSuperset(of: ["Z_PK", "Z_ENT", "Z_OPT", "ZIDENTIFIER"]),
              noteData.isSuperset(of: ["Z_OPT", "ZNOTE", "ZDATA"]) else {
            throw NotesErrors.schemaUnsupported("core object columns are missing")
        }
        var entities: [String: Int64] = [:]
        for row in try snapshot.query("SELECT Z_ENT, Z_NAME FROM Z_PRIMARYKEY") {
            if let name = row.string("Z_NAME"), let number = row.int64("Z_ENT") { entities[name] = number }
        }
        for name in ["ICAccount", "ICFolder", "ICNote"] where entities[name] == nil {
            throw NotesErrors.schemaUnsupported("entity \(name) is missing")
        }
        let storeUUID = try snapshot.query("SELECT Z_UUID FROM Z_METADATA LIMIT 1").first?.string("Z_UUID")
        guard let storeUUID, !storeUUID.isEmpty else {
            throw NotesErrors.schemaUnsupported("the store identifier is missing")
        }
        var columns: [NotesColumn: String] = [:]
        for column in NotesColumn.allCases {
            columns[column] = NotesColumn.candidates[column]?.first(where: stored.contains)
        }
        for column in NotesColumn.required where columns[column] == nil {
            throw NotesErrors.schemaUnsupported("a required safety column is missing")
        }
        return NotesSchema(storeUUID: storeUUID, entities: entities, columns: columns)
    }

    private static func columnNames(of table: String, in snapshot: NotesSQLSnapshot) throws -> Set<String> {
        let rows = try snapshot.query("SELECT name FROM pragma_table_info(?)", [.text(table)])
        return Set(rows.compactMap { $0.string("name") })
    }
}

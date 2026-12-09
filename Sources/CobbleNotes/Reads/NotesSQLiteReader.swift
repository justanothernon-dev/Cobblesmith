import Foundation
import SmithCore
import SmithSQLite

/// Reads **Notes Accounts**, **Notes Folders** and **Note** metadata from one snapshot, bound to the
/// caller's permitted accounts.
struct NotesSQLiteReader {
    let snapshot: NotesSQLSnapshot
    let schema: NotesSchema
    let scope: NotesAccountScope
    let folders: [Int64: NotesFolderRecord]
    let storeRootURL: URL

    init(snapshot: NotesSQLSnapshot, configuration: NotesServiceConfiguration, storeRootURL: URL) throws {
        self.snapshot = snapshot
        self.storeRootURL = storeRootURL
        schema = try NotesSchemaResolver.resolve(snapshot)
        scope = try NotesAccountResolver(config: configuration.config, rule: configuration.scopeRule)
            .scope(in: snapshot, schema: schema)
        folders = try Self.loadFolders(snapshot: snapshot, schema: schema, accountKeys: scope.primaryKeys)
    }

    static func inList(_ keys: [Int64]) -> String {
        keys.isEmpty ? "(NULL)" : "(" + keys.map(String.init).joined(separator: ",") + ")"
    }

    /// Folders that are trashed or deleted themselves, or sit under one that is.
    var trashFolderKeys: [Int64] {
        folders.values.filter(isInTrash).map(\.primaryKey).sorted()
    }

    // MARK: - Accounts and folders

    func accountItems() throws -> [NotesAccountItem] {
        let counts = try noteCounts()
        let trash = Set(trashFolderKeys)
        return scope.accounts.map { account in
            let owned = folders.values.filter { $0.accountKey == account.primaryKey }
            let live = owned.filter { !trash.contains($0.primaryKey) }
            return NotesAccountItem(
                account: account.label, accountId: account.identifier, accountName: account.name,
                accountType: account.type,
                noteCount: live.reduce(0) { $0 + (counts[$1.primaryKey] ?? 0) },
                folderCount: live.count
            )
        }
    }

    func folderItems(account: String?, includeTrashed: Bool) throws -> [NotesFolderItem] {
        let accountKeys = Set(try scope.selection(account).map(\.primaryKey))
        let counts = try noteCounts()
        let trash = Set(trashFolderKeys)
        let visible = folders.values.filter { folder in
            guard let key = folder.accountKey, accountKeys.contains(key) else { return false }
            return includeTrashed || !trash.contains(folder.primaryKey)
        }
        let ordered = visible.sorted { first, second in
            if first.accountKey != second.accountKey { return (first.accountKey ?? 0) < (second.accountKey ?? 0) }
            return first.path == second.path ? first.primaryKey < second.primaryKey : first.path < second.path
        }
        return ordered
            .map { folder in
                NotesFolderItem(
                    id: folder.identifier,
                    account: scope.account(primaryKey: folder.accountKey)?.label ?? "",
                    name: folder.name, path: folder.path,
                    parentId: folder.parentKey.flatMap { folders[$0]?.identifier },
                    kind: folder.kind, noteCount: counts[folder.primaryKey] ?? 0
                )
            }
    }

    /// The folders a `--folder` value names: an identifier, a path, or a name, within the given accounts.
    func folderKeys(matching value: String, in accounts: [NotesAccountRecord]) throws -> [Int64] {
        let accountKeys = Set(accounts.map(\.primaryKey))
        let wanted = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let owned = folders.values.filter { folder in
            folder.accountKey.map(accountKeys.contains) == true && !folder.isDeleted
        }
        for candidates in [
            owned.filter { $0.identifier.lowercased() == wanted },
            owned.filter { $0.path.lowercased() == wanted },
            owned.filter { $0.name.lowercased() == wanted }
        ] where !candidates.isEmpty {
            return candidates.map(\.primaryKey).sorted()
        }
        throw NotesErrors.notFound("Notes Folder")
    }

    private func noteCounts() throws -> [Int64: Int] {
        let rows = try snapshot.query("""
            SELECT \(schema.sql(.noteFolder, "n")) AS folder, COUNT(*) AS total
            FROM \(NotesSchema.objectTable) n
            WHERE n.Z_ENT = \(schema.entity("ICNote")) AND \(schema.visibleNote("n"))
              AND \(schema.sql(.noteAccount, "n")) IN \(Self.inList(scope.primaryKeys))
            GROUP BY 1
            """)
        var counts: [Int64: Int] = [:]
        for row in rows {
            if let folder = row.int64("folder") { counts[folder] = Int(row.int64("total") ?? 0) }
        }
        return counts
    }

    private static func loadFolders(
        snapshot: NotesSQLSnapshot, schema: NotesSchema, accountKeys: [Int64]
    ) throws -> [Int64: NotesFolderRecord] {
        let rows = try snapshot.query("""
            SELECT f.Z_PK AS pk, f.Z_OPT AS revision, f.ZIDENTIFIER AS identifier,
                   \(schema.sql(.folderTitle, "f")) AS name,
                   \(schema.sql(.folderAccount, "f")) AS account, \(schema.sql(.folderParent, "f")) AS parent,
                   \(schema.sql(.folderType, "f")) AS type, \(schema.sql(.markedForDeletion, "f")) AS deleted,
                   \(schema.sql(.smartQuery, "f")) AS smartQuery,
                   \(schema.sql(.shareData, "f")) IS NOT NULL AS shared
            FROM \(NotesSchema.objectTable) f
            WHERE f.Z_ENT = \(schema.entity("ICFolder"))
              AND \(schema.sql(.folderAccount, "f")) IN \(inList(accountKeys))
            """)
        var records: [Int64: NotesFolderRecord] = [:]
        for row in rows {
            guard let key = row.int64("pk"), let identifier = row.string("identifier") else { continue }
            records[key] = NotesFolderRecord(
                primaryKey: key, identifier: identifier, name: row.string("name") ?? "",
                accountKey: row.int64("account"), parentKey: row.int64("parent"), type: row.int64("type") ?? 0,
                revision: String(row.int64("revision") ?? 0),
                isDeleted: row.bool("deleted"), hasSmartQuery: !(row.string("smartQuery") ?? "").isEmpty,
                isShared: row.bool("shared")
            )
        }
        for key in records.keys {
            var names: [String] = []
            var current = records[key]
            var visited: Set<Int64> = []
            while let folder = current, visited.insert(folder.primaryKey).inserted {
                names.insert(folder.name, at: 0)
                current = folder.parentKey.flatMap { records[$0] }
            }
            records[key]?.path = names.joined(separator: "/")
        }
        return records
    }

    // MARK: - Notes

    func noteRows(_ filter: NotesNoteFilter) throws -> [NotesNoteRow] {
        let modified = "COALESCE(\(schema.sql(.modified, "n")), 0)"
        var select = noteSelect(matchText: filter.matchText)
        var conditions = [
            "n.Z_ENT = \(schema.entity("ICNote"))",
            filter.includeDeleted ? "1" : schema.visibleNote("n"),
            "\(schema.sql(.noteAccount, "n")) IN \(Self.inList(filter.accountKeys))"
        ]
        if let folderKeys = filter.folderKeys {
            conditions.append("\(schema.sql(.noteFolder, "n")) IN \(Self.inList(folderKeys))")
        }
        if !filter.excludedFolderKeys.isEmpty {
            let excluded = Self.inList(filter.excludedFolderKeys)
            conditions.append("COALESCE(\(schema.sql(.noteFolder, "n")), -1) NOT IN \(excluded)")
        }
        if filter.pinnedOnly { conditions.append("COALESCE(\(schema.sql(.pinned, "n")), 0) != 0") }
        if filter.unlockedOnly { conditions.append("COALESCE(\(schema.sql(.locked, "n")), 0) = 0") }
        if let updatedAfter = filter.updatedAfter {
            conditions.append("\(modified) > ?")
            select.bindings.append(.real(updatedAfter.timeIntervalSinceReferenceDate))
        }
        if let cursor = filter.cursor {
            conditions.append("(\(modified) < ? OR (\(modified) = ? AND n.Z_PK < ?))")
            select.bindings += [.real(cursor.modified), .real(cursor.modified), .integer(cursor.primaryKey)]
        }
        for condition in filter.conditions {
            conditions.append(condition.sql)
            select.bindings += condition.bindings
        }
        let sql = """
            \(select.sql)
            WHERE \(conditions.joined(separator: " AND "))
            ORDER BY \(modified) DESC, n.Z_PK DESC LIMIT ?
            """
        return try snapshot.query(sql, select.bindings + [.integer(Int64(filter.limit))]).compactMap(NotesNoteRow.init)
    }

    /// The one **Note** an identifier or `x-coredata://` ID names. A note outside the permitted accounts
    /// answers exactly like a missing one.
    func note(matching rawID: String, includeDeleted: Bool = false) throws -> NotesNoteRow {
        let value = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        var filter = NotesNoteFilter(accountKeys: scope.primaryKeys, limit: 1)
        filter.includeDeleted = includeDeleted
        if value.lowercased().hasPrefix("x-coredata://") {
            guard let key = schema.notePrimaryKey(coreDataID: value) else { throw NotesErrors.notFound("Note") }
            filter.conditions = [NotesSQLFragment(sql: "n.Z_PK = ?", bindings: [.integer(key)])]
        } else {
            filter.conditions = [NotesSQLFragment(
                sql: "n.ZIDENTIFIER IN (?, ?, ?)",
                bindings: [.text(value), .text(value.uppercased()), .text(value.lowercased())]
            )]
        }
        guard !value.isEmpty, let row = try noteRows(filter).first else { throw NotesErrors.notFound("Note") }
        return row
    }

    func item(for row: NotesNoteRow, view: OutputView) -> NoteReadItem {
        let folder = row.folderKey.flatMap { folders[$0] }
        var item = NoteReadItem(
            id: row.identifier.uppercased(),
            account: scope.account(primaryKey: row.accountKey)?.label ?? "",
            folderId: folder?.identifier ?? "",
            folderPath: folder?.path ?? "",
            title: row.title,
            snippet: row.isLocked ? nil : row.snippet.flatMap { $0.isEmpty ? nil : $0 },
            createdAt: Self.timestamp(row.created ?? row.modified),
            modifiedAt: Self.timestamp(row.modified),
            revision: row.revision
        )
        item.pinned = row.isPinned ? true : nil
        item.locked = row.isLocked ? true : nil
        item.trashed = folder?.isTrash == true ? true : nil
        item.shared = row.isShared ? true : nil
        item.legacyHtmlOnly = row.hasLegacyHTML && row.dataOpt == nil ? true : nil
        item.hasChecklist = row.hasChecklist ? true : nil
        item.hasTable = row.tableCount > 0 ? true : nil
        item.hasAttachments = row.attachmentCount > 0 ? true : nil
        if view == .full {
            item.coreDataId = schema.coreDataID(notePrimaryKey: row.primaryKey)
        }
        return item
    }

    func list(_ query: NotesListQuery) throws -> SmithPage<EmptyOutcomeExtras, NoteReadItem> {
        let accounts = try scope.selection(query.account)
        let limit = min(max(query.limit, 1), NotesListQuery.maxLimit)
        var filter = NotesNoteFilter(accountKeys: accounts.map(\.primaryKey), limit: limit + 1)
        filter.folderKeys = try query.folder.map { try folderKeys(matching: $0, in: accounts) }
        if !query.includeTrashed { filter.excludedFolderKeys = trashFolderKeys }
        filter.pinnedOnly = query.pinnedOnly
        filter.updatedAfter = query.updatedAfter
        filter.cursor = try NotesCursor.decode(query.cursor)
        let rows = try noteRows(filter)
        let page = rows.prefix(limit)
        let nextCursor = rows.count > limit ? page.last?.cursor.encoded : nil
        var warnings: [String] = []
        let items = try page.map { row in
            var item = item(for: row, view: query.view)
            if query.view == .full, !row.isLocked {
                do {
                    warnings += try hydrate(&item, from: row, wrapUntrusted: false, failClosed: false)
                } catch let error as SmithError where error.code == NotesErrors.noteUnreadable.code {
                    warnings.append("Omitted the body of \(item.id): it could not be decoded.")
                }
            }
            return item
        }
        return SmithPage(outcome: SmithOutcome(nextCursor: nextCursor, warnings: warnings), results: items)
    }

}

extension NotesSQLiteReader {
    /// Core Data reference-date seconds as ISO-8601 UTC.
    static func timestamp(_ seconds: Double) -> String {
        Date(timeIntervalSinceReferenceDate: seconds).ISO8601Format()
    }

    private func noteSelect(matchText: String?) -> NotesSQLFragment {
        let attachments = """
            FROM \(NotesSchema.objectTable) a
            WHERE a.Z_ENT = \(schema.entity("ICAttachment")) AND \(schema.sql(.attachmentNote, "a")) = n.Z_PK
              AND \(schema.live("a"))
            """
        var match = NotesSQLFragment(sql: "0")
        if let matchText, !matchText.isEmpty {
            let pattern = "%" + matchText
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_") + "%"
            // A Locked Note is matched by its title only.
            match = NotesSQLFragment(
                sql: """
                    (\(schema.sql(.noteTitle, "n")) LIKE ? ESCAPE '\\'
                     OR (COALESCE(\(schema.sql(.locked, "n")), 0) = 0
                         AND \(schema.sql(.snippet, "n")) LIKE ? ESCAPE '\\'))
                    """,
                bindings: [.text(pattern), .text(pattern)]
            )
        }
        let shareData = schema.sql(.shareData, "n")
        let legacy = schema.sql(.legacyHTML, "n")
        let sql = """
            SELECT n.Z_PK AS pk, n.ZIDENTIFIER AS identifier, n.Z_OPT AS opt,
                   \(schema.sql(.noteAccount, "n")) AS account, \(schema.sql(.noteFolder, "n")) AS folder,
                   \(schema.sql(.noteTitle, "n")) AS title, \(schema.sql(.snippet, "n")) AS snippet,
                   \(schema.sql(.created, "n")) AS created, \(schema.sql(.modified, "n")) AS modified,
                   \(schema.sql(.markedForDeletion, "n")) AS deleted,
                   \(schema.sql(.needsInitialFetch, "n")) AS placeholder,
                   \(schema.sql(.locked, "n")) AS locked, \(schema.sql(.pinned, "n")) AS pinned,
                   (\(shareData) IS NOT NULL AND length(\(shareData)) > 0) AS shared,
                   (\(legacy) IS NOT NULL AND length(\(legacy)) > 0) AS legacy,
                   \(schema.sql(.hasChecklist, "n")) AS checklist,
                   \(match.sql) AS matchesText,
                   (SELECT d.Z_OPT FROM \(NotesSchema.noteDataTable) d WHERE d.ZNOTE = n.Z_PK LIMIT 1) AS dataOpt,
                   (SELECT SUM(a.Z_OPT) \(attachments)) AS attachmentOpt,
                   (SELECT COUNT(*) \(attachments)) AS attachmentCount,
                   (SELECT COUNT(*) \(attachments)
                      AND \(schema.sql(.typeUTI, "a")) = '\(NotesAttachmentRow.tableUTI)') AS tableCount
            FROM \(NotesSchema.objectTable) n
            """
        return NotesSQLFragment(sql: sql, bindings: match.bindings)
    }
}

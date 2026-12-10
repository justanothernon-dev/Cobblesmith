import Foundation

extension NotesWriteCoordinator {
    public func createFolder(name: String, parent: String?, account: String?) async throws -> Page {
        try await perform { reader in
            let container = try reader.container(account: account, folder: parent, defaultAccount: defaultAccount)
            try reader.checkName(name, account: container.owner.primaryKey, parent: container.folder?.primaryKey)
            let path = [container.folder?.path, name].compactMap { $0 }.joined(separator: "/")
            let preview = NotesWriteReceipt(id: "", account: container.owner.label,
                                            folderId: container.folder?.identifier, folderPath: path, name: name,
                                            action: "folder.create", engine: "scriptingBridge")
            return NotesPreparedWrite(mutation: .createFolder(container, name), preview: preview)
        }
    }

    public func renameFolder(target: String, name: String, account: String?) async throws -> Page {
        try await perform { reader in
            let folder = try reader.regularFolder(target, account: account)
            guard !folder.isShared else { throw NotesErrors.folderShared }
            try reader.checkName(name, account: folder.accountKey, parent: folder.parentKey, except: folder.primaryKey)
            var receipt = reader.folderReceipt(folder, action: "folder.rename")
            receipt.name = name
            receipt.folderPath = [folder.parentKey.flatMap { reader.folders[$0]?.path }, name]
                .compactMap { $0 }.joined(separator: "/")
            return NotesPreparedWrite(mutation: .renameFolder(reader.coreID(folder), name), preview: receipt)
        }
    }

    public func trashFolder(target: String, account: String?) async throws -> Page {
        try await perform { reader in
            let folder = try reader.regularFolder(target, account: account)
            // Trashing a folder also trashes every folder beneath it.
            guard !reader.sharesSubtree(of: folder) else { throw NotesErrors.folderShared }
            try reader.checkNoProtectedNotes(in: folder)
            var receipt = reader.folderReceipt(folder, action: "folder.trash")
            receipt.trashed = true
            return NotesPreparedWrite(mutation: .trashFolder(reader.coreID(folder)), preview: receipt)
        }
    }
}

private extension NotesSQLiteReader {
    func regularFolder(_ target: String, account: String?) throws -> NotesFolderRecord {
        let folder = try writeFolder(target, account: account, includeTrashFolder: true)
        guard folder.type == 0, folder.kind == "folder" else {
            throw NotesErrors.blocked("system_folder", "Only regular Notes Folders can be changed.")
        }
        return folder
    }

    func checkName(_ name: String, account: Int64?, parent: Int64?, except: Int64? = nil) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NotesErrors.usage("invalid_folder_name", "Provide a nonempty folder name.")
        }
        guard let account else { throw NotesErrors.notFound("Notes Account") }
        let siblings = try snapshot.query("""
            SELECT 1 FROM \(NotesSchema.objectTable) f WHERE f.Z_ENT = \(schema.entity("ICFolder"))
              AND \(schema.sql(.folderAccount, "f")) = ? AND \(schema.sql(.folderParent, "f")) IS ?
              AND \(schema.live("f")) AND f.Z_PK != ? AND \(schema.sql(.folderTitle, "f")) = ? COLLATE NOCASE
            LIMIT 1
            """, [.integer(account), parent.map { .integer($0) } ?? .null, .integer(except ?? -1), .text(name)])
        if !siblings.isEmpty {
            throw NotesErrors.blocked("duplicate_folder", "A sibling folder already has this name.")
        }
    }

    func checkNoProtectedNotes(in folder: NotesFolderRecord) throws {
        guard let account = folder.accountKey else { return }
        let rows = try snapshot.query("""
            WITH RECURSIVE subtree(pk) AS (
                SELECT ?
                UNION
                SELECT f.Z_PK FROM \(NotesSchema.objectTable) f JOIN subtree ON \(schema.sql(.folderParent, "f")) = pk
                WHERE f.Z_ENT = \(schema.entity("ICFolder")) AND \(schema.sql(.folderAccount, "f")) = ?
                  AND \(schema.live("f"))
            )
            SELECT MAX(CASE WHEN COALESCE(\(schema.sql(.locked, "n")), 0) != 0 THEN 1 ELSE 0 END) AS locked,
                   MAX(CASE WHEN \(schema.sql(.shareData, "n")) IS NOT NULL THEN 1 ELSE 0 END) AS shared
            FROM \(NotesSchema.objectTable) n
            WHERE n.Z_ENT = \(schema.entity("ICNote")) AND \(schema.visibleNote("n"))
              AND \(schema.sql(.noteAccount, "n")) = ?
              AND \(schema.sql(.noteFolder, "n")) IN (SELECT pk FROM subtree)
            """, [.integer(folder.primaryKey), .integer(account), .integer(account)])
        if rows.first?.bool("locked") == true { throw NotesErrors.noteLocked }
        if rows.first?.bool("shared") == true {
            throw NotesErrors.blocked("note_shared", "This folder contains a shared Note.")
        }
    }
}

import Foundation

extension NotesWriteCoordinator {
    public func createFolder(_ request: NotesFolderCreateRequest) async throws -> Page {
        try await perform(.init(folder: request.parent), dryRun: request.dryRun) { reader in
            let parent = try reader.container(account: request.account, folder: request.parent,
                                              defaultAccount: defaultAccount)
            try reader.checkName(request.name, account: parent.owner.primaryKey, parent: parent.folder?.primaryKey)
            let path = [parent.folder?.path, request.name].compactMap { $0 }.joined(separator: "/")
            let preview = NotesWriteReceipt(id: "", account: parent.owner.label, folderId: parent.folder?.identifier,
                                            folderPath: path, name: request.name, action: "folder.create",
                                            engine: "dryRun")
            return NotesPreparedWrite(mutation: .createFolder(parent, request.name), preview: preview)
        }
    }

    public func renameFolder(_ request: NotesFolderRenameRequest) async throws -> Page {
        try await perform(.init(folder: request.folder), dryRun: request.dryRun) { reader in
            let folder = try reader.regularFolder(request.folder, account: request.account)
            try reader.checkName(request.name, account: folder.accountKey, parent: folder.parentKey,
                                 except: folder.primaryKey)
            var receipt = reader.folderReceipt(folder, action: "folder.rename")
            receipt.name = request.name
            receipt.folderPath = [folder.parentKey.flatMap { reader.folders[$0]?.path }, request.name]
                .compactMap { $0 }.joined(separator: "/")
            return NotesPreparedWrite(mutation: .renameFolder(reader.coreID(folder), request.name), preview: receipt)
        }
    }

    public func trashFolder(_ request: NotesFolderTrashRequest) async throws -> Page {
        try await trashFolder(request, requiringSmokePrefix: false)
    }

    func trashFolder(_ request: NotesFolderTrashRequest, requiringSmokePrefix: Bool) async throws -> Page {
        try await perform(.init(folder: request.folder), dryRun: request.dryRun) { reader in
            let folder = try reader.regularFolder(request.folder, account: request.account)
            if requiringSmokePrefix { try NotesSmokeReaper.validateSmokeName(folder.name) }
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

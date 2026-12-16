import Foundation
import SmithCore

extension NotesServiceConfiguration {
    func withWriteReader<T>(requireWAL: Bool, checkPermissions: Bool = true,
                            _ body: (NotesSQLiteReader) throws -> T) throws -> T {
        let locator = NotesStoreLocator(self)
        return try locator.withSnapshot(requireWAL: requireWAL, checkPermissions: checkPermissions) {
            try body(NotesSQLiteReader(snapshot: $0, configuration: self, storeRootURL: locator.storeRootURL))
        }
    }
}

extension NotesSQLiteReader {
    func coreID(_ folder: NotesFolderRecord) -> String {
        "x-coredata://\(schema.storeUUID)/ICFolder/p\(folder.primaryKey)"
    }

    func isInTrash(_ folder: NotesFolderRecord) -> Bool {
        var current: NotesFolderRecord? = folder
        var visited = Set<Int64>()
        while let item = current, visited.insert(item.primaryKey).inserted {
            if item.isTrash || item.isDeleted { return true }
            current = item.parentKey.flatMap { folders[$0] }
        }
        return false
    }

    /// True when the folder or any folder beneath it is shared.
    func sharesSubtree(of folder: NotesFolderRecord) -> Bool {
        folders.values.contains { candidate in
            guard candidate.isShared else { return false }
            var current: NotesFolderRecord? = candidate
            var visited = Set<Int64>()
            while let item = current, visited.insert(item.primaryKey).inserted {
                if item.primaryKey == folder.primaryKey { return true }
                current = item.parentKey.flatMap { folders[$0] }
            }
            return false
        }
    }

    func writeFolder(_ target: String, account: String?, includeTrashFolder: Bool = false) throws -> NotesFolderRecord {
        let keys = Set(try scope.selection(account).map(\.primaryKey))
        let active = folders.values.filter { folder in
            folder.accountKey.map(keys.contains) == true &&
                (!isInTrash(folder) || (includeTrashFolder && folder.isTrash))
        }
        let exact = active.filter {
            $0.identifier.caseInsensitiveCompare(target) == .orderedSame ||
                coreID($0).caseInsensitiveCompare(target) == .orderedSame
        }
        let isID = target.hasPrefix("x-coredata://") || UUID(uuidString: target) != nil
        let matches = exact.isEmpty && !isID ? active.filter {
            $0.path.caseInsensitiveCompare(target) == .orderedSame ||
                $0.name.caseInsensitiveCompare(target) == .orderedSame
        } : exact
        guard let folder = matches.first else { throw NotesErrors.notFound("Notes Folder") }
        guard matches.count == 1 else { throw NotesErrors.ambiguous }
        return folder
    }

    func container(account: String?, folder: String?, defaultAccount: String?) throws -> NotesWriteContainer {
        let folder = try folder.map { try writeFolder($0, account: account) }
        let owner: NotesAccountRecord
        if let folder, let account = scope.account(primaryKey: folder.accountKey) {
            guard folder.kind != "smart" else {
                throw NotesErrors.blocked("smart_folder", "Choose a regular destination folder.")
            }
            owner = account
        } else {
            let accounts = try scope.selection(account ?? defaultAccount)
            guard let first = accounts.first else { throw NotesErrors.notFound("Notes Account") }
            guard accounts.count == 1 else { throw NotesErrors.ambiguous }
            owner = first
        }
        let accountID = "x-coredata://\(schema.storeUUID)/ICAccount/p\(owner.primaryKey)"
        return NotesWriteContainer(owner: owner, folder: folder, coreID: folder.map(coreID) ?? accountID)
    }

    func checkedNote(_ id: String, revision: String?) throws -> NotesNoteRow {
        let note = try note(matching: id, includeDeleted: true)
        guard !note.isPlaceholder else { throw NotesErrors.notFound("Note") }
        guard !note.isLocked else { throw NotesErrors.noteLocked }
        guard !note.isShared else { throw NotesErrors.blocked("note_shared", "This Note is shared.") }
        let folder = note.folderKey.flatMap { folders[$0] }
        guard !note.isDeleted, folder.map(isInTrash) != true else {
            throw NotesErrors.blocked("note_already_trashed", "This Note is already in Recently Deleted.")
        }
        guard let folder, folder.accountKey == note.accountKey else { throw NotesErrors.notFound("Notes Folder") }
        if let revision, revision != note.revision {
            throw NotesErrors.blocked("revision_conflict", "The Note has changed since the supplied revision.")
        }
        return note
    }

    func noteReceipt(_ row: NotesNoteRow, action: String) -> NotesWriteReceipt {
        let item = item(for: row)
        return NotesWriteReceipt(id: item.id, coreDataId: schema.coreDataID(notePrimaryKey: row.primaryKey),
                                 account: item.account,
                                 folderId: item.folderId, folderPath: item.folderPath, title: item.title,
                                 revision: item.revision, action: action, engine: "scriptingBridge",
                                 trashed: row.isDeleted || row.folderKey.flatMap { folders[$0] }.map(isInTrash) == true)
    }

    func folderReceipt(_ row: NotesFolderRecord, action: String) -> NotesWriteReceipt {
        NotesWriteReceipt(id: row.identifier, coreDataId: coreID(row),
                          account: scope.account(primaryKey: row.accountKey)?.label ?? "",
                          folderId: row.parentKey.flatMap { folders[$0]?.identifier }, folderPath: row.path,
                          name: row.name, revision: row.revision, action: action, engine: "scriptingBridge",
                          trashed: isInTrash(row))
    }
}

struct NotesWriteContainer: Sendable {
    let owner: NotesAccountRecord
    let folder: NotesFolderRecord?
    let coreID: String
}

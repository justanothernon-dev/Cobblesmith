import Foundation

/// The values carried across dispatch are independent of the closed pre-write SQLite transaction.
struct NotesPreparedWrite {
    let mutation: Mutation
    var preview: NotesWriteReceipt
    var previousRevision: String?
    var previousBodyVersion: Int64?

    enum Mutation {
        case create(NotesWriteContainer, String)
        case update(String, title: String?, html: String?)
        case move(String, destination: String)
        case trash(String)
        case createFolder(NotesWriteContainer, String)
        case renameFolder(String, String)
        case trashFolder(String)

        func dispatch(on bridge: any NotesBridgeControlling) throws -> String {
            switch self {
            case let .create(parent, html):
                return try bridge.createNote(containerCoreDataID: parent.coreID,
                                             isFolder: parent.folder != nil, htmlBody: html)
            case let .update(key, title, html):
                try bridge.updateNote(noteCoreDataID: key, newTitle: title, htmlBody: html)
                return key
            case let .move(key, destination):
                try bridge.moveNote(noteCoreDataID: key, destinationFolderCoreDataID: destination)
                return key
            case let .trash(key):
                try bridge.trashNote(noteCoreDataID: key)
                return key
            case let .createFolder(parent, name):
                return try bridge.createFolder(parentCoreDataID: parent.coreID,
                                               parentIsFolder: parent.folder != nil, name: name)
            case let .renameFolder(key, name):
                try bridge.renameFolder(folderCoreDataID: key, newName: name)
                return key
            case let .trashFolder(key):
                try bridge.trashFolder(folderCoreDataID: key)
                return key
            }
        }
    }

    func readbackTarget(_ key: String) -> NotesWriteTargets {
        switch mutation {
        case .createFolder, .renameFolder, .trashFolder: .init(folder: key)
        default: .init(note: key)
        }
    }

    func confirmed(in reader: NotesSQLiteReader, key: String) throws -> NotesWriteReceipt? {
        let receipt: NotesWriteReceipt
        switch mutation {
        case .createFolder, .renameFolder, .trashFolder:
            guard let folder = reader.folders.values.first(where: {
                reader.coreID($0).caseInsensitiveCompare(key) == .orderedSame ||
                    $0.identifier.caseInsensitiveCompare(key) == .orderedSame
            }) else { return nil }
            receipt = reader.folderReceipt(folder, action: preview.action)
        default:
            let note = try reader.note(matching: key, includeDeleted: true)
            if let previousBodyVersion, note.dataOpt == previousBodyVersion { return nil }
            receipt = reader.noteReceipt(note, action: preview.action)
        }
        let matchesID = receipt.coreDataId?.caseInsensitiveCompare(key) == .orderedSame ||
            receipt.id.caseInsensitiveCompare(key) == .orderedSame
        guard matchesID,
              receipt.account == preview.account,
              preview.id.isEmpty || preview.id == receipt.id,
              receipt.trashed == preview.trashed else { return nil }
        if preview.trashed == true { return receipt }
        guard receipt.title == preview.title || preview.title == nil,
              receipt.name == preview.name,
              receipt.revision != previousRevision else { return nil }
        switch mutation {
        case let .create(parent, _) where parent.folder == nil: break // Notes selects the account's default folder.
        default:
            guard receipt.folderId == preview.folderId else { return nil }
        }
        return receipt
    }
}

import Foundation

/// The values carried across dispatch are independent of the closed pre-write SQLite transaction.
struct NotesPreparedWrite: Sendable {
    let mutation: Mutation
    var preview: NotesWriteReceipt
    var previousRevision: String?
    var previousBodyVersion: Int64?

    enum Mutation: Sendable {
        case create(NotesWriteContainer, String)
        case update(String, title: String?, html: String?)
        case move(String, destination: String)
        case trash(String)
        case createFolder(NotesWriteContainer, String)
        case renameFolder(String, String)
        case trashFolder(String)

        var targetsFolder: Bool {
            switch self {
            case .createFolder, .renameFolder, .trashFolder: true
            default: false
            }
        }
    }

    func confirmed(in reader: NotesSQLiteReader, key: String) throws -> NotesWriteReceipt? {
        let receipt: NotesWriteReceipt
        if mutation.targetsFolder {
            guard let folder = reader.folders.values.first(where: {
                reader.coreID($0).caseInsensitiveCompare(key) == .orderedSame ||
                    $0.identifier.caseInsensitiveCompare(key) == .orderedSame
            }) else { return nil }
            receipt = reader.folderReceipt(folder, action: preview.action)
        } else {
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
        guard receipt.revision != previousRevision,
              Self.normalized(receipt.name) == Self.normalized(preview.name) else { return nil }
        switch mutation {
        // The returned Core Data ID, account and folder prove creation; Notes may reshape the title.
        case let .create(parent, _):
            if parent.folder == nil { return receipt } // Notes selects the account's default folder.
        default:
            guard preview.title == nil || Self.normalized(receipt.title) == Self.normalized(preview.title) else {
                return nil
            }
        }
        return receipt.folderId == preview.folderId ? receipt : nil
    }

    /// Notes trims titles and names and collapses runs of spaces and tabs.
    static func normalized(_ text: String?) -> String? {
        text.map {
            $0.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

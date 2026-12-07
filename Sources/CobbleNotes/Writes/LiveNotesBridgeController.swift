import CNotesScriptingBridge
import Foundation

public struct LiveNotesBridgeController: NotesBridgeControlling {
    public init() {}

    private func perform<T>(_ call: (inout Int, inout NSError?) -> T?) throws -> T {
        var status = 0
        var error: NSError?
        guard let result = call(&status, &error), error == nil else {
            throw NotesBridgeError(appleEventStatus: status == 0 ? nil : status,
                                   message: error?.localizedDescription ?? "Notes did not confirm the Apple Event.",
                                   mutationAcknowledged: error?.domain == "CNotesScriptingBridge.inserted")
        }
        return result
    }

    public func createNote(containerCoreDataID: String, isFolder: Bool, htmlBody: String) throws -> String {
        try perform { CNSBCreateNote(containerCoreDataID, isFolder, htmlBody, &$0, &$1) }
    }

    public func updateNote(noteCoreDataID: String, newTitle: String?, htmlBody: String?) throws {
        _ = try perform { CNSBUpdateNote(noteCoreDataID, newTitle, htmlBody, &$0, &$1) ? true : nil }
    }

    public func moveNote(noteCoreDataID: String, destinationFolderCoreDataID: String) throws {
        _ = try perform { CNSBMoveNote(noteCoreDataID, destinationFolderCoreDataID, &$0, &$1) ? true : nil }
    }

    public func trashNote(noteCoreDataID: String) throws {
        _ = try perform { CNSBTrashNote(noteCoreDataID, &$0, &$1) ? true : nil }
    }

    public func createFolder(parentCoreDataID: String, parentIsFolder: Bool, name: String) throws -> String {
        try perform { CNSBCreateFolder(parentCoreDataID, parentIsFolder, name, &$0, &$1) }
    }

    public func renameFolder(folderCoreDataID: String, newName: String) throws {
        _ = try perform { CNSBRenameFolder(folderCoreDataID, newName, &$0, &$1) ? true : nil }
    }

    public func trashFolder(folderCoreDataID: String) throws {
        _ = try perform { CNSBTrashFolder(folderCoreDataID, &$0, &$1) ? true : nil }
    }
}

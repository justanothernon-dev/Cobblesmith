import CNotesScriptingBridge
import Foundation

/// Structured error raised by `CNotesScriptingBridge` or test-double bridge implementations.
public struct NotesBridgeError: Error, Sendable, Equatable {
    public let appleEventStatus: Int?
    public let message: String
    public let mutationAcknowledged: Bool

    var isAuthorizationDenial: Bool {
        !mutationAcknowledged && [-1743, -1744].contains(appleEventStatus)
    }

    public init(appleEventStatus: Int? = nil, message: String, mutationAcknowledged: Bool = false) {
        self.appleEventStatus = appleEventStatus
        self.message = message
        self.mutationAcknowledged = mutationAcknowledged
    }
}

/// Apple Event seam targeting exact `x-coredata://` object identifiers in `Notes.app`.
protocol NotesBridgeSending: Sendable {
    /// Executes one Apple Event mutation and returns the created or mutated object's Core Data ID.
    func send(_ mutation: NotesPreparedWrite.Mutation) throws -> String
}

/// Production sender calling the `CNSB*` Objective-C bridge functions directly.
struct LiveNotesBridgeSender: NotesBridgeSending {
    func send(_ mutation: NotesPreparedWrite.Mutation) throws -> String {
        switch mutation {
        case let .create(parent, html):
            return try call { CNSBCreateNote(parent.coreID, parent.folder != nil, html, &$0, &$1) }
        case let .update(key, title, html):
            return try confirm(key) { CNSBUpdateNote(key, title, html, &$0, &$1) }
        case let .move(key, destination):
            return try confirm(key) { CNSBMoveNote(key, destination, &$0, &$1) }
        case let .trash(key):
            return try confirm(key) { CNSBTrashNote(key, &$0, &$1) }
        case let .createFolder(parent, name):
            return try call { CNSBCreateFolder(parent.coreID, parent.folder != nil, name, &$0, &$1) }
        case let .renameFolder(key, name):
            return try confirm(key) { CNSBRenameFolder(key, name, &$0, &$1) }
        case let .trashFolder(key):
            return try confirm(key) { CNSBTrashFolder(key, &$0, &$1) }
        }
    }

    private func confirm(_ key: String, _ body: (inout Int, inout NSError?) -> Bool) throws -> String {
        try call { body(&$0, &$1) ? key : nil }
    }

    private func call(_ body: (inout Int, inout NSError?) -> String?) throws -> String {
        var status = 0
        var error: NSError?
        guard let result = body(&status, &error), error == nil else {
            throw NotesBridgeError(appleEventStatus: status == 0 ? nil : status,
                                   message: error?.localizedDescription ?? "Notes did not confirm the Apple Event.",
                                   mutationAcknowledged: error?.domain == "CNotesScriptingBridge.inserted")
        }
        return result
    }
}

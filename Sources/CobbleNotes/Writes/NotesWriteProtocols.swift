import Foundation
import SmithCore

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

/// Objective-C `ScriptingBridge` seam targeting exact `x-coredata://` object identifiers in `Notes.app`.
public protocol NotesBridgeControlling: Sendable {
    func createNote(containerCoreDataID: String, isFolder: Bool, htmlBody: String) throws -> String
    func updateNote(noteCoreDataID: String, newTitle: String?, htmlBody: String?) throws
    func moveNote(noteCoreDataID: String, destinationFolderCoreDataID: String) throws
    func trashNote(noteCoreDataID: String) throws
    func createFolder(parentCoreDataID: String, parentIsFolder: Bool, name: String) throws -> String
    func renameFolder(folderCoreDataID: String, newName: String) throws
    func trashFolder(folderCoreDataID: String) throws
}

/// Pre-lane background launcher ensuring `Notes.app` is running (`activates = false`), Automation is permitted,
/// and `NoteStore.sqlite-shm` is open before a write enters the `notes` **Write Lane**.
public protocol NotesAppLaunching: Sendable {
    func ensureReadyForWrite(storeRootURL: URL, environment: any SystemEnvironment) async throws
    func launchHiddenForAuthorization() throws
}

/// Subprocess Shortcut execution seam populated in Slice 4.
public protocol NotesShortcutsRunning: Sendable {
    func runShortcut(uuid: String, inputJSON: Data) async throws -> Data
}

/// Deterministic clock and sleep seam for bounded WAL readback polling tests.
public protocol NotesClock: Sendable {
    func nowMilliseconds() -> Int
    func sleep(milliseconds: Int) async throws
}

/// Default production clock backed by `ContinuousClock` and `Task.sleep`.
public struct LiveNotesClock: NotesClock {
    private let epoch = ContinuousClock.now

    public init() {}

    public func nowMilliseconds() -> Int {
        let elapsed = epoch.duration(to: ContinuousClock.now)
        let components = elapsed.components
        return Int(components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000)
    }

    public func sleep(milliseconds: Int) async throws {
        guard milliseconds > 0 else { return }
        try await Task.sleep(for: .milliseconds(milliseconds))
    }
}

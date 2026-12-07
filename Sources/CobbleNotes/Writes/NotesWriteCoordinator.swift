import Foundation
import SmithCore

/// Coordinates pre-lane `Notes.app` launch, in-lane `SmithSQLite` precondition checks, `CNotesScriptingBridge`
/// dispatch, and bounded host-side WAL readback verification.
public struct NotesWriteCoordinator: Sendable {
    public let serviceConfiguration: NotesServiceConfiguration
    public let bridge: any NotesBridgeControlling
    public let launcher: any NotesAppLaunching
    public let executor: NotesSerialExecutor
    public let clock: any NotesClock
    public let readbackTimeoutMilliseconds: Int

    public init(
        serviceConfiguration: NotesServiceConfiguration,
        bridge: any NotesBridgeControlling,
        launcher: any NotesAppLaunching,
        executor: NotesSerialExecutor = NotesSerialExecutor(),
        clock: any NotesClock = LiveNotesClock(),
        readbackTimeoutMilliseconds: Int = 250
    ) {
        self.serviceConfiguration = serviceConfiguration
        self.bridge = bridge
        self.launcher = launcher
        self.executor = executor
        self.clock = clock
        self.readbackTimeoutMilliseconds = readbackTimeoutMilliseconds
    }

    public func create(_ request: NotesCreateRequest) async throws -> SmithPage<EmptyOutcomeExtras, NotesWriteReceipt> {
        throw SmithError(code: "not_implemented", message: "NotesWriteCoordinator.create stub.")
    }

    public func update(_ request: NotesUpdateRequest) async throws -> SmithPage<EmptyOutcomeExtras, NotesWriteReceipt> {
        throw SmithError(code: "not_implemented", message: "NotesWriteCoordinator.update stub.")
    }

    public func move(_ request: NotesMoveRequest) async throws -> SmithPage<EmptyOutcomeExtras, NotesWriteReceipt> {
        throw SmithError(code: "not_implemented", message: "NotesWriteCoordinator.move stub.")
    }

    public func trash(_ request: NotesTrashRequest) async throws -> SmithPage<EmptyOutcomeExtras, NotesWriteReceipt> {
        throw SmithError(code: "not_implemented", message: "NotesWriteCoordinator.trash stub.")
    }

    public func createFolder(
        _ request: NotesFolderCreateRequest
    ) async throws -> SmithPage<EmptyOutcomeExtras, NotesWriteReceipt> {
        throw SmithError(code: "not_implemented", message: "NotesWriteCoordinator.createFolder stub.")
    }

    public func renameFolder(
        _ request: NotesFolderRenameRequest
    ) async throws -> SmithPage<EmptyOutcomeExtras, NotesWriteReceipt> {
        throw SmithError(code: "not_implemented", message: "NotesWriteCoordinator.renameFolder stub.")
    }

    public func trashFolder(
        _ request: NotesFolderTrashRequest
    ) async throws -> SmithPage<EmptyOutcomeExtras, NotesWriteReceipt> {
        throw SmithError(code: "not_implemented", message: "NotesWriteCoordinator.trashFolder stub.")
    }
}

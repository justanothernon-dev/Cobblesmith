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
        readbackTimeoutMilliseconds: Int = 1_250
    ) {
        self.serviceConfiguration = serviceConfiguration
        self.bridge = bridge
        self.launcher = launcher
        self.executor = executor
        self.clock = clock
        self.readbackTimeoutMilliseconds = readbackTimeoutMilliseconds
    }

    public typealias Page = SmithPage<EmptyOutcomeExtras, NotesWriteReceipt>

    public func prepareForWrite() async throws {
        let root = NotesStoreLocator(serviceConfiguration).storeRootURL
        try await launcher.ensureReadyForWrite(storeRootURL: root, environment: serviceConfiguration.environment)
    }

    var defaultAccount: String? {
        serviceConfiguration.config.domainConfig(NotesConfiguration.self, for: "notes")?.defaultAccount
    }

    func perform(_ targets: NotesWriteTargets, dryRun: Bool,
                 prepare: @escaping @Sendable (NotesSQLiteReader) throws -> NotesPreparedWrite)
        async throws -> Page {
        if dryRun {
            var receipt = try serviceConfiguration.withWriteReader(targets, requireWAL: false, prepare).preview
            receipt.engine = "dryRun"
            return Page(outcome: SmithOutcome(dryRun: true), results: [receipt])
        }
        try await prepareForWrite()
        return try await executor.runUncancelled {
            let start = clock.nowMilliseconds()
            let plan = try serviceConfiguration.withWriteReader(targets, requireWAL: true, prepare)
            let key: String
            do {
                key = try plan.mutation.dispatch(on: bridge)
            } catch let error as NotesBridgeError where error.isAuthorizationDenial {
                throw NotesErrors.automationDenied
            } catch {
                throw NotesErrors.uncertain("\(plan.preview.action), \(plan.preview.id): \(error)")
            }
            let deadline = clock.nowMilliseconds() + readbackTimeoutMilliseconds
            var attempts = 0
            repeat {
                attempts += 1
                if var receipt = try? serviceConfiguration.withWriteReader(
                    plan.readbackTarget(key), requireWAL: true, checkPermissions: false, {
                        try plan.confirmed(in: $0, key: key)
                    }
                ) {
                    receipt.readbackAttempts = attempts
                    receipt.elapsedMs = clock.nowMilliseconds() - start
                    return Page(outcome: SmithOutcome(), results: [receipt])
                }
                let remaining = deadline - clock.nowMilliseconds()
                if remaining <= 0 { break }
                do {
                    try await clock.sleep(milliseconds: min(10, remaining))
                } catch { break }
            } while clock.nowMilliseconds() <= deadline
            throw NotesErrors.uncertain("\(plan.preview.action), \(key)")
        }
    }

    public func create(_ request: NotesCreateRequest) async throws -> Page {
        try await perform(.init(folder: request.folder), dryRun: request.dryRun) { reader in
            let target = try reader.container(account: request.account, folder: request.folder,
                                              defaultAccount: defaultAccount)
            let html = NotesHTMLFormatter.body(title: request.title, text: request.body, html: request.htmlBody)
            let receipt = NotesWriteReceipt(id: "", account: target.owner.label, folderId: target.folder?.identifier,
                                            folderPath: target.folder?.path, title: request.title,
                                            action: "create", engine: "dryRun")
            return NotesPreparedWrite(mutation: .create(target, html), preview: receipt)
        }
    }

    public func update(_ request: NotesUpdateRequest) async throws -> Page {
        try await perform(.init(note: request.id), dryRun: request.dryRun) { reader in
            let row = try reader.checkedNote(request.id, revision: request.ifRevision)
            try NotesPreservationVerifier.check(row, in: reader)
            let key = reader.schema.coreDataID(notePrimaryKey: row.primaryKey)
            let title = request.title ?? row.title
            let changesBody = request.body != nil || request.htmlBody != nil
            let html = changesBody ? NotesHTMLFormatter.body(title: title, text: request.body, html: request.htmlBody)
                : nil
            var receipt = reader.noteReceipt(row, action: "update")
            receipt.title = title
            return NotesPreparedWrite(mutation: .update(key, title: request.title, html: html), preview: receipt,
                                      previousRevision: row.revision,
                                      previousBodyVersion: changesBody ? row.dataOpt : nil)
        }
    }

    public func move(_ request: NotesMoveRequest) async throws -> Page {
        try await perform(.init(note: request.id, folder: request.folder), dryRun: request.dryRun) { reader in
            let folder = try reader.writeFolder(request.folder, account: request.account)
            let row = try reader.checkedNote(request.id, revision: request.ifRevision)
            guard row.accountKey == folder.accountKey else {
                throw NotesErrors.blocked("cross_account_move", "Choose a folder in the Note's account.")
            }
            guard folder.kind != "smart" else { throw NotesErrors.blocked("smart_folder", "Choose a regular folder.") }
            var receipt = reader.noteReceipt(row, action: "move")
            receipt.folderId = folder.identifier
            receipt.folderPath = folder.path
            let key = reader.schema.coreDataID(notePrimaryKey: row.primaryKey)
            return NotesPreparedWrite(mutation: .move(key, destination: reader.coreID(folder)), preview: receipt)
        }
    }

    public func trash(_ request: NotesTrashRequest) async throws -> Page {
        try await perform(.init(note: request.id), dryRun: request.dryRun) { reader in
            let row = try reader.checkedNote(request.id, revision: request.ifRevision)
            var receipt = reader.noteReceipt(row, action: "trash")
            receipt.trashed = true
            return NotesPreparedWrite(mutation: .trash(reader.schema.coreDataID(notePrimaryKey: row.primaryKey)),
                                      preview: receipt)
        }
    }
}

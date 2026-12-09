import Foundation
import SmithCore

/// Coordinates in-lane `SmithSQLite` precondition checks, `CNotesScriptingBridge` dispatch, and bounded
/// host-side readback verification. `Notes.app` launches itself on the first Apple Event when it is closed.
public struct NotesWriteCoordinator: Sendable {
    public typealias Page = SmithPage<EmptyOutcomeExtras, NotesWriteReceipt>

    public let serviceConfiguration: NotesServiceConfiguration
    let bridge: any NotesBridgeSending
    let readbackTimeoutMilliseconds: Int

    public init(serviceConfiguration: NotesServiceConfiguration, readbackTimeoutMilliseconds: Int = 8_000) {
        self.init(serviceConfiguration: serviceConfiguration, bridge: LiveNotesBridgeSender(),
                  readbackTimeoutMilliseconds: readbackTimeoutMilliseconds)
    }

    init(
        serviceConfiguration: NotesServiceConfiguration,
        bridge: any NotesBridgeSending = LiveNotesBridgeSender(),
        readbackTimeoutMilliseconds: Int = 8_000
    ) {
        self.serviceConfiguration = serviceConfiguration
        self.bridge = bridge
        self.readbackTimeoutMilliseconds = readbackTimeoutMilliseconds
    }

    var defaultAccount: String? {
        serviceConfiguration.config.domainConfig(NotesConfiguration.self, for: "notes")?.defaultAccount
    }

    /// Runs in an unstructured task so a caller that disconnects mid-write still lets the dispatched Apple
    /// Event and its readback finish before the Write Lane is released.
    func perform(_ prepare: @escaping @Sendable (NotesSQLiteReader) throws -> NotesPreparedWrite) async throws -> Page {
        try await Task { try await dispatchAndConfirm(prepare) }.value
    }

    private func dispatchAndConfirm(
        _ prepare: @Sendable (NotesSQLiteReader) throws -> NotesPreparedWrite
    ) async throws -> Page {
        let clock = ContinuousClock()
        let start = clock.now
        // Guards read the live WAL when Notes is open and a guarded immutable snapshot when it is quit.
        let plan = try serviceConfiguration.withWriteReader(requireWAL: false, prepare)
        let key: String
        do {
            key = try bridge.send(plan.mutation)
        } catch let error as NotesBridgeError where error.isAuthorizationDenial {
            throw NotesErrors.automationDenied
        } catch {
            throw NotesErrors.uncertain("\(plan.preview.action), \(plan.preview.id): \(error)")
        }
        let deadline = start.advanced(by: .milliseconds(readbackTimeoutMilliseconds))
        var attempts = 0
        repeat {
            attempts += 1
            if var receipt = try? serviceConfiguration.withWriteReader(
                requireWAL: true, checkPermissions: false, { try plan.confirmed(in: $0, key: key) }
            ) {
                let elapsed = start.duration(to: clock.now).components
                receipt.readbackAttempts = attempts
                receipt.elapsedMs = Int(elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000)
                return Page(outcome: SmithOutcome(), results: [receipt])
            }
            try? await Task.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(10))), clock: clock)
        } while clock.now < deadline
        throw NotesErrors.uncertain("\(plan.preview.action), \(key)")
    }

    public func create(title: String?, body: String?, folder: String?, account: String?) async throws -> Page {
        try await perform { reader in
            let target = try reader.container(account: account, folder: folder, defaultAccount: defaultAccount)
            let receipt = NotesWriteReceipt(id: "", account: target.owner.label, folderId: target.folder?.identifier,
                                            folderPath: target.folder?.path, title: title,
                                            action: "create", engine: "scriptingBridge")
            return NotesPreparedWrite(mutation: .create(target, Self.plainTextHTML(title: title, text: body)),
                                      preview: receipt)
        }
    }

    public func update(id: String, title: String?, body: String?, ifRevision: String?) async throws -> Page {
        try await perform { reader in
            let row = try reader.checkedNote(id, revision: ifRevision)
            try NotesPreservationVerifier.check(row, in: reader)
            let key = reader.schema.coreDataID(notePrimaryKey: row.primaryKey)
            let newTitle = title ?? row.title
            let html = body.map { Self.plainTextHTML(title: newTitle, text: $0) }
            var receipt = reader.noteReceipt(row, action: "update")
            receipt.title = newTitle
            return NotesPreparedWrite(mutation: .update(key, title: title, html: html), preview: receipt,
                                      previousRevision: row.revision,
                                      previousBodyVersion: body != nil ? row.dataOpt : nil)
        }
    }

    public func move(id: String, folder: String, account: String?, ifRevision: String?) async throws -> Page {
        try await perform { reader in
            let destination = try reader.writeFolder(folder, account: account)
            let row = try reader.checkedNote(id, revision: ifRevision)
            guard row.accountKey == destination.accountKey else {
                throw NotesErrors.blocked("cross_account_move", "Choose a folder in the Note's account.")
            }
            guard destination.kind != "smart" else {
                throw NotesErrors.blocked("smart_folder", "Choose a regular folder.")
            }
            var receipt = reader.noteReceipt(row, action: "move")
            receipt.folderId = destination.identifier
            receipt.folderPath = destination.path
            let key = reader.schema.coreDataID(notePrimaryKey: row.primaryKey)
            return NotesPreparedWrite(mutation: .move(key, destination: reader.coreID(destination)), preview: receipt)
        }
    }

    public func trash(id: String, ifRevision: String?) async throws -> Page {
        try await perform { reader in
            let row = try reader.checkedNote(id, revision: ifRevision)
            var receipt = reader.noteReceipt(row, action: "trash")
            receipt.trashed = true
            return NotesPreparedWrite(mutation: .trash(reader.schema.coreDataID(notePrimaryKey: row.primaryKey)),
                                      preview: receipt)
        }
    }

    /// Plain text as the HTML `body` ScriptingBridge expects: a bold title line, then one `<div>` per line.
    private static func plainTextHTML(title: String?, text: String?) -> String {
        func escape(_ line: String) -> String {
            line.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "'", with: "&#39;")
        }
        var lines = (text ?? "").replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        if text == nil || (title != nil && lines.first == title) { lines.removeFirst() }
        let heading = title.map { "<div><b>\(escape($0))</b></div>" } ?? ""
        return heading + lines.map { "<div>\($0.isEmpty ? "<br>" : escape($0))</div>" }.joined()
    }
}

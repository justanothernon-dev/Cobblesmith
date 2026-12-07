import Foundation
import SmithCore

/// The **Note** a rich command changes and the receipt action it reports.
struct NotesRichTarget: Sendable {
    var id: String
    var action: String
    var ifRevision: String?
    var dryRun: Bool
}

/// One helper Shortcut run and the proof its change must leave in the store.
struct NotesRichStep: Sendable {
    var action: String
    var text = ""
    var section = ""
    var prepend = false
    var change = ""
    var tag = ""
    var attachmentURL: URL?
    var attachmentData: (name: String, data: Data)?
    var verify: @Sendable (_ before: NotesRichState, _ after: NotesRichState) -> Bool

    func requestJSON(for state: NotesRichState) -> Data {
        NotesBridgeTemporaryFiles.requestJSON([
            "action": action, "title": state.item.title, "scopeText": state.scopeText, "text": text,
            "section": section, "prepend": prepend ? "true" : "", "change": change, "tag": tag
        ])
    }
}

/// The `0600` request and output files of one helper Shortcut run, removed on return and on a signal.
struct NotesBridgeTemporaryFiles {
    let request: URL
    let output: URL
    let attachment: URL?
    private let attachmentDir: URL?
    private let cleanup: UUID

    init(
        directory: URL, request data: Data, outputExtension: String,
        attachmentData: (name: String, data: Data)? = nil
    ) throws {
        let stem = "notes-bridge-" + UUID().uuidString
        let request = directory.appendingPathComponent(stem + ".json")
        let output = directory.appendingPathComponent(stem + "." + outputExtension)
        let attDir = attachmentData.map { _ in directory.appendingPathComponent(stem + "-att", isDirectory: true) }
        let attURL = attachmentData.flatMap { attDir?.appendingPathComponent($0.name) }
        self.request = request
        self.output = output
        attachment = attURL
        attachmentDir = attDir
        let toClean = [request, output] + (attDir.map { [$0] } ?? [])
        cleanup = SmithSignalCleanup.register {
            for url in toClean { try? FileManager.default.removeItem(at: url) }
        }
        let files = FileManager.default
        let mode: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        let prepared = (try? files.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )) != nil
        var stagedAttachment = true
        if let attachmentData, let attDir, let attURL {
            let dirOK = (try? files.createDirectory(
                at: attDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )) != nil
            stagedAttachment = dirOK && files.createFile(
                atPath: attURL.path, contents: attachmentData.data, attributes: mode
            )
        }
        guard prepared, stagedAttachment, files.createFile(atPath: request.path, contents: data, attributes: mode),
              files.createFile(atPath: output.path, contents: nil, attributes: mode) else {
            remove()
            throw SmithError(
                code: "notes_shortcut_request_failed", message: "The helper Shortcut request could not be staged.",
                exitCode: .runtimeOrUncertainFailure, retrySafe: true
            )
        }
    }

    func remove() {
        SmithSignalCleanup.unregister(cleanup)
        for url in [request, output] + (attachmentDir.map { [$0] } ?? []) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Every key is present as a string, so the workflow never prompts for a missing value.
    static func requestJSON(_ fields: [String: String]) -> Data {
        var request = Dictionary(
            uniqueKeysWithValues: NotesShortcutsWorkflowGenerator.requestKeys.map { ($0, "") }
        )
        request.merge(fields) { _, new in new }
        return (try? JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])) ?? Data("{}".utf8)
    }
}

extension NotesShortcutsBridge {
    /// Notes must be running with its store open before the serialized block starts.
    func ensureNotesReady() async throws {
        try await launcher.ensureReadyForWrite(
            storeRootURL: NotesStoreLocator(serviceConfiguration).storeRootURL,
            environment: serviceConfiguration.environment
        )
    }

    /// The pinned Shortcut UUID, once the manifest, the installed Shortcut, and the Notes intents all check out.
    func requireBridge(_ operations: [NotesRichOperation]) async throws -> String {
        // Without a manifest there is nothing to verify, so Shortcuts is not asked for its list.
        guard manifestStore.exists() else { throw NotesErrors.shortcutNotInstalled }
        let installed = try await controller.listInstalledShortcuts()
        let manifest = try manifestStore.loadVerified(installedShortcuts: installed)
        for operation in operations { try probe.requireSupport(for: operation) }
        return manifest.shortcutUUID
    }

    /// A dry run checks the Note and previews; a real run dispatches each step and proves it by readback.
    func performRich(
        _ target: NotesRichTarget,
        requiring operations: [NotesRichOperation],
        prepare: @escaping @Sendable (NotesSQLiteReader, NotesRichState) throws -> [NotesRichStep]
    ) async throws -> WritePage {
        let targets = NotesWriteTargets(note: target.id)
        let plan: @Sendable (Bool) throws -> (state: NotesRichState, steps: [NotesRichStep]) = { requireWAL in
            try serviceConfiguration.withWriteReader(targets, requireWAL: requireWAL) { reader in
                let state = try reader.richState(
                    target.id, action: target.action, guarding: .write(revision: target.ifRevision)
                )
                return (state, try prepare(reader, state))
            }
        }
        if target.dryRun {
            var receipt = try plan(false).state.receipt
            receipt.engine = "dryRun"
            return WritePage(outcome: SmithOutcome(dryRun: true), results: [receipt])
        }
        let shortcutUUID = try await requireBridge(operations)
        try await ensureNotesReady()
        return try await executor.runUncancelled {
            let start = clock.nowMilliseconds()
            var (state, steps) = try plan(true)
            var attempts = 0
            for step in steps {
                try await dispatch(step, state: state, shortcutUUID: shortcutUUID, context: target.action)
                let confirmed = try await pollReadback(target.action) {
                    let after = try readState(target)
                    return step.verify(state, after) ? after : nil
                }
                guard confirmed.value.preserves(state) else {
                    throw NotesErrors.uncertain("\(target.action), \(target.id): existing Note content changed")
                }
                state = confirmed.value
                attempts += confirmed.attempts
            }
            var receipt = state.receipt
            receipt.elapsedMs = clock.nowMilliseconds() - start
            receipt.readbackAttempts = attempts
            return WritePage(outcome: SmithOutcome(), results: [receipt])
        }
    }

    func readState(_ target: NotesRichTarget) throws -> NotesRichState {
        try serviceConfiguration.withWriteReader(
            NotesWriteTargets(note: target.id), requireWAL: true, checkPermissions: false
        ) {
            try $0.richState(target.id, action: target.action, guarding: .readback)
        }
    }

    /// Runs one step. Once the Shortcut has been started, a failure leaves the Note's state unknown.
    private func dispatch(
        _ step: NotesRichStep, state: NotesRichState, shortcutUUID: String, context: String
    ) async throws {
        let files = try NotesBridgeTemporaryFiles(
            directory: temporaryDirectoryURL, request: step.requestJSON(for: state), outputExtension: "txt",
            attachmentData: step.attachmentData
        )
        defer { files.remove() }
        let attachmentFile = files.attachment ?? step.attachmentURL
        do {
            try await controller.runShortcut(
                uuid: shortcutUUID, inputFiles: [files.request] + (attachmentFile.map { [$0] } ?? []),
                outputURL: files.output, outputTypeUTI: "public.plain-text",
                timeoutMilliseconds: shortcutDeadlineMilliseconds
            )
        } catch {
            let detail = (error as? SmithError)?.message ?? String(describing: error)
            throw NotesErrors.uncertain("\(context), \(state.item.id): \(detail)")
        }
        let status = (try? String(contentsOf: files.output, encoding: .utf8)) ?? ""
        if status.contains(NotesShortcutsWorkflowGenerator.refusedMarker) { throw NotesErrors.shortcutRefused }
    }

    /// Polls the store until `read` returns a value, or reports an Uncertain Write when the budget runs out.
    func pollReadback<T>(_ context: String, _ read: () throws -> T?) async throws -> (value: T, attempts: Int) {
        let deadline = clock.nowMilliseconds() + readbackTimeoutMilliseconds
        var attempts = 0
        repeat {
            attempts += 1
            if let value = try? read() { return (value, attempts) }
            let remaining = deadline - clock.nowMilliseconds()
            if remaining <= 0 { break }
            do {
                try await clock.sleep(milliseconds: min(10, remaining))
            } catch { break }
        } while clock.nowMilliseconds() <= deadline
        throw NotesErrors.uncertain(context)
    }
}

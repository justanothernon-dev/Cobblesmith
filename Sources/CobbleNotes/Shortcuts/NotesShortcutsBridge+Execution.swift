import Foundation
import SmithCore

/// The **Note** a rich command changes and the receipt action it reports.
struct NotesRichTarget: Sendable {
    var id: String
    var action: String
    var ifRevision: String?
}

/// One helper Shortcut run and the proof its change must leave in the store.
struct NotesRichStep: Sendable {
    var action: String
    var text = ""
    var section = ""
    var prepend = false
    var change = ""
    var tag = ""
    var attachmentData: (name: String, data: Data)?
    var verify: @Sendable (_ before: NotesRichState, _ after: NotesRichState) -> Bool

    func requestJSON(for state: NotesRichState) -> Data {
        NotesBridgeTemporaryFiles.requestJSON([
            "action": action, "title": state.item.title, "scopeText": state.scopeText, "text": text,
            "section": section, "prepend": prepend ? "true" : "", "change": change, "tag": tag
        ])
    }

    /// The item this step adds or removes, as named in a partial-failure message.
    var item: String { tag.isEmpty ? text : "#" + tag }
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
    /// The pinned Shortcut UUID, once the manifest, the installed Shortcut, and the Notes intents all check out.
    func requireBridge(_ operations: [NotesRichOperation]) async throws -> String {
        // Without a manifest there is nothing to verify, so Shortcuts is not asked for its list.
        guard manifestStore.exists() else { throw NotesErrors.shortcutNotInstalled }
        let installed = try await controller.listInstalledShortcuts()
        let manifest = try manifestStore.loadVerified(installedShortcuts: installed)
        for operation in operations { try probe.requireSupport(for: operation) }
        return manifest.shortcutUUID
    }

    /// Dispatches each step and proves it by readback. Runs in an unstructured task so a caller that
    /// disconnects mid-write still lets the Shortcut and its readback finish before the Write Lane is released.
    func performRich(
        _ target: NotesRichTarget,
        requiring operations: [NotesRichOperation],
        prepare: @escaping @Sendable (NotesSQLiteReader, NotesRichState) throws -> [NotesRichStep]
    ) async throws -> WritePage {
        let shortcutUUID = try await requireBridge(operations)
        return try await Task { try await runRich(target, shortcutUUID: shortcutUUID, prepare: prepare) }.value
    }

    private func runRich(
        _ target: NotesRichTarget, shortcutUUID: String,
        prepare: @Sendable (NotesSQLiteReader, NotesRichState) throws -> [NotesRichStep]
    ) async throws -> WritePage {
        let clock = ContinuousClock()
        let start = clock.now
        // Guards read the live WAL when Notes is open and a guarded immutable snapshot when it is quit.
        let planned = try serviceConfiguration.withWriteReader(requireWAL: false) { reader in
            let state = try reader.richState(
                target.id, action: target.action, guarding: .write(revision: target.ifRevision)
            )
            let steps = try prepare(reader, state)
            if !steps.isEmpty { try reader.requireUniqueShortcutTarget(state) }
            return (state: state, steps: steps)
        }
        var state = planned.state
        var attempts = 0
        var confirmedItems: [String] = []
        for (index, step) in planned.steps.enumerated() {
            do {
                if index > 0 { try requireUniqueShortcutTarget(state) }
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
            } catch {
                // Earlier steps already changed the Note, so no failure after them can mean nothing changed.
                guard !confirmedItems.isEmpty else { throw error }
                let detail = (error as? SmithError)?.message ?? String(describing: error)
                throw NotesErrors.uncertain(
                    "\(target.action), \(target.id): already confirmed \(confirmedItems.joined(separator: ", ")); "
                        + "then \(step.item) failed: \(detail)"
                )
            }
            confirmedItems.append(step.item)
        }
        var receipt = state.receipt
        receipt.elapsedMs = Self.milliseconds(from: start, to: clock.now)
        receipt.readbackAttempts = attempts
        return WritePage(outcome: SmithOutcome(), results: [receipt])
    }

    func readState(_ target: NotesRichTarget) throws -> NotesRichState {
        try serviceConfiguration.withWriteReader(requireWAL: true, checkPermissions: false) {
            try $0.richState(target.id, action: target.action, guarding: .readback)
        }
    }

    /// Refuses before dispatch unless exactly one live Note in any Notes Account carries the title and body
    /// line the helper Shortcut filters on, so the Shortcut cannot act on another Note.
    func requireUniqueShortcutTarget(_ state: NotesRichState) throws {
        try serviceConfiguration.withWriteReader(requireWAL: false, checkPermissions: false) {
            try $0.requireUniqueShortcutTarget(state)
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
        do {
            try await controller.runShortcut(
                uuid: shortcutUUID, inputFiles: [files.request] + (files.attachment.map { [$0] } ?? []),
                outputURL: files.output, outputTypeUTI: "public.plain-text",
                timeoutMilliseconds: shortcutDeadlineMilliseconds
            )
        } catch {
            let detail = (error as? SmithError)?.message ?? String(describing: error)
            throw NotesErrors.uncertain("\(context), \(state.item.id): \(detail)")
        }
        try requireOKStatus(files.output, context: "\(context), \(state.item.id)")
    }

    /// A non-PDF action succeeded only when the Shortcut reported the v2 success marker.
    func requireOKStatus(_ output: URL, context: String) throws {
        let status = ((try? String(contentsOf: output, encoding: .utf8)) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if status == NotesShortcutsWorkflowGenerator.refusedStatus { throw NotesErrors.shortcutRefused }
        guard status == NotesShortcutsWorkflowGenerator.okStatus else {
            throw NotesErrors.uncertain("\(context): the helper Shortcut did not report success")
        }
    }

    /// Polls the store until `read` returns a value, or reports an Uncertain Write when the budget runs out.
    /// A Note that became a Locked Note fails at once, as no later read can confirm it.
    func pollReadback<T>(_ context: String, _ read: () throws -> T?) async throws -> (value: T, attempts: Int) {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(readbackTimeoutMilliseconds))
        var attempts = 0
        repeat {
            attempts += 1
            do {
                if let value = try read() { return (value, attempts) }
            } catch let error as SmithError where error.code == NotesErrors.noteLocked.code {
                throw error
            } catch {}
            try? await Task.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(10))), clock: clock)
        } while clock.now < deadline
        throw NotesErrors.uncertain(context)
    }

    static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Int {
        Int(start.duration(to: end) / .milliseconds(1))
    }
}

extension NotesSQLiteReader {
    func requireUniqueShortcutTarget(_ state: NotesRichState) throws {
        guard try shortcutTargetMatchCount(title: state.item.title, scopeText: state.scopeText) == 1 else {
            throw NotesErrors.shortcutRefused
        }
    }
    /// Live Notes in every Notes Account, outside Recently Deleted and any trashed ancestor folder, whose title
    /// is `title` and whose body holds `scopeText`. A same-title Locked Note or undecodable body counts as a
    /// match, because the helper Shortcut might still select it.
    func shortcutTargetMatchCount(title: String, scopeText: String) throws -> Int {
        let folderRows = try snapshot.query("""
            SELECT f.Z_PK AS pk, \(schema.sql(.folderParent, "f")) AS parent,
                   (\(schema.sql(.folderType, "f")) = 1 OR NOT \(schema.live("f"))) AS trashed
            FROM \(NotesSchema.objectTable) f
            WHERE f.Z_ENT = \(schema.entity("ICFolder"))
            """)
        var parents: [Int64: Int64] = [:]
        var trashed: Set<Int64> = []
        for row in folderRows {
            guard let key = row.int64("pk") else { continue }
            parents[key] = row.int64("parent")
            if row.bool("trashed") { trashed.insert(key) }
        }
        func inTrash(_ folder: Int64) -> Bool {
            var current: Int64? = folder
            var visited: Set<Int64> = []
            while let key = current, visited.insert(key).inserted {
                if trashed.contains(key) { return true }
                current = parents[key]
            }
            return false
        }
        let legacy = schema.sql(.legacyHTML, "n")
        let noteRows = try snapshot.query("""
            SELECT n.Z_PK AS pk, \(schema.sql(.noteFolder, "n")) AS folder,
                   \(schema.sql(.locked, "n")) AS locked,
                   (\(legacy) IS NOT NULL AND length(\(legacy)) > 0) AS legacy
            FROM \(NotesSchema.objectTable) n
            WHERE n.Z_ENT = \(schema.entity("ICNote")) AND \(schema.live("n"))
              AND \(schema.sql(.noteTitle, "n")) = ?
            """, [.text(title)])
        return noteRows.filter { row in
            guard let key = row.int64("pk") else { return false }
            if let folder = row.int64("folder"), inTrash(folder) { return false }
            if row.bool("locked") || row.bool("legacy") { return true }
            let data: Data?
            do { data = try noteData(for: key) } catch { return true }
            guard let data else { return scopeText.isEmpty }
            guard let body = try? renderedBody(data, for: key) else { return true }
            return body.plainText.contains(scopeText)
        }.count
    }
}

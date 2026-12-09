import Darwin
import Foundation
import SmithCore

/// What a Markdown create resolved before dispatch, independent of the closed pre-write snapshot.
private struct NotesMarkdownCreatePlan: Sendable {
    var explicitTitle: String?
    var expectedFragments: [String]
    var accountKey: Int64
    var highestKey: Int64
    var folderKey: Int64?
    var folderCoreID: String?
}

/// The newly created **Note** as one readback saw it.
private struct NotesCreatedNote: Sendable {
    var coreDataID: String
    var folderKey: Int64?
    var receipt: NotesWriteReceipt
}

extension NotesShortcutsBridge {
    private var defaultAccount: String? {
        serviceConfiguration.config.domainConfig(NotesConfiguration.self, for: "notes")?.defaultAccount
    }

    /// Notes creates the Markdown Note in the default iCloud folder; a requested folder is reached by a
    /// verified move inside the same unstructured task, so a disconnecting caller cannot cut it short.
    public func createMarkdown(
        title: String?, body: String?, folder: String?, account: String?
    ) async throws -> WritePage {
        let markdown = NotesRichContent.markdownDocument(title: title, body: body)
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NotesErrors.usage("invalid_markdown_body", "Supply a title or a Markdown body.")
        }
        let shortcutUUID = try await requireBridge([.createMarkdown])
        return try await Task {
            try await runCreateMarkdown(shortcutUUID, title: title, body: body, folder: folder, account: account)
        }.value
    }

    private func runCreateMarkdown(
        _ shortcutUUID: String, title: String?, body: String?, folder: String?, account: String?
    ) async throws -> WritePage {
        let clock = ContinuousClock()
        let start = clock.now
        let defaultAccount = defaultAccount
        let prepared = try serviceConfiguration.withWriteReader(requireWAL: false) {
            try $0.markdownCreatePlan(
                title: title, body: body, folder: folder, account: account, defaultAccount: defaultAccount
            )
        }
        try await runCreateShortcut(shortcutUUID, markdown: NotesRichContent.markdownDocument(title: title, body: body))
        var created = try await pollReadback("create") { try createdNote(prepared, in: nil) }
        var attempts = created.attempts
        if let folderKey = prepared.folderKey, let folderCoreID = prepared.folderCoreID,
           created.value.folderKey != folderKey {
            try await moveCreatedNote(created.value, to: folderCoreID)
            created = try await pollReadback("create, \(created.value.receipt.id)") {
                try createdNote(prepared, in: folderKey)
            }
            attempts += created.attempts
        }
        var receipt = created.value.receipt
        receipt.elapsedMs = Self.milliseconds(from: start, to: clock.now)
        receipt.readbackAttempts = attempts
        return WritePage(outcome: SmithOutcome(), results: [receipt])
    }

    /// The Shortcut writes the Note from another process, so Notes' scripting view can briefly not know it yet
    /// (`-1728`); that unacknowledged miss is retried every 250 ms until the retry window closes.
    private func moveCreatedNote(_ created: NotesCreatedNote, to folderCoreID: String) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(moveRetryTimeoutMilliseconds))
        while true {
            do {
                _ = try scriptingBridge.send(.move(created.coreDataID, destination: folderCoreID))
                return
            } catch let error as NotesBridgeError
                        where error.appleEventStatus == -1728 && !error.mutationAcknowledged && clock.now < deadline {
                try? await Task.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(250))), clock: clock)
            } catch {
                throw NotesErrors.uncertain("create, \(created.receipt.id): the Note was not moved")
            }
        }
    }

    /// Once the Shortcut has been started, a failure leaves it unknown whether Notes created the Note.
    private func runCreateShortcut(_ shortcutUUID: String, markdown: String) async throws {
        let files = try NotesBridgeTemporaryFiles(
            directory: temporaryDirectoryURL,
            request: NotesBridgeTemporaryFiles.requestJSON(["action": "create-markdown", "text": markdown]),
            outputExtension: "txt"
        )
        defer { files.remove() }
        do {
            try await controller.runShortcut(
                uuid: shortcutUUID, inputFiles: [files.request], outputURL: files.output,
                outputTypeUTI: "public.plain-text", timeoutMilliseconds: shortcutDeadlineMilliseconds
            )
        } catch {
            let detail = (error as? SmithError)?.message ?? String(describing: error)
            throw NotesErrors.uncertain("create: \(detail)")
        }
        do {
            try requireOKStatus(files.output, context: "create")
        } catch let error as SmithError where error.code == NotesErrors.shortcutRefused.code {
            // Creating selects no existing Note, so a refusal here is unexpected output, not a clean refusal.
            throw NotesErrors.uncertain("create: the helper Shortcut did not report success")
        }
    }

    private func createdNote(_ plan: NotesMarkdownCreatePlan, in folderKey: Int64?) throws -> NotesCreatedNote? {
        try serviceConfiguration.withWriteReader(requireWAL: true, checkPermissions: false) {
            try $0.createdNote(after: plan, in: folderKey)
        }
    }

    /// Read-only on the Note, so a shared Note exports; only a Locked Note is refused. The destination is
    /// checked before the Shortcut runs, and the PDF is published atomically.
    public func exportPDF(id: String, outputPath: String, overwrite: Bool) async throws -> PDFPage {
        let context = serviceConfiguration.exportValidationContext ?? SmithPathValidationContext()
        let destination = try SmithPathSafety.validatedOutputFile(outputPath, requireAbsolute: true, context: context)
        close(try SmithPathSafety.openOutputDirectory(destination.deletingLastPathComponent()))
        if !overwrite, FileManager.default.fileExists(atPath: destination.path) {
            throw SmithPublishErrorPolicy.standard.destinationExists(destination)
        }
        try serviceConfiguration.withWriteReader(requireWAL: false) { reader in
            let row = try reader.note(matching: id)
            guard !row.isLocked else { throw NotesErrors.noteLocked }
        }
        let shortcutUUID = try await requireBridge([.exportPDF])
        return try await Task {
            try await runExportPDF(id: id, destination: destination, overwrite: overwrite, shortcutUUID: shortcutUUID)
        }.value
    }

    private func runExportPDF(
        id: String, destination: URL, overwrite: Bool, shortcutUUID: String
    ) async throws -> PDFPage {
        let state = try serviceConfiguration.withWriteReader(requireWAL: false, checkPermissions: false) { reader in
            let state = try reader.richState(id, action: "export-pdf", guarding: .export)
            try reader.requireUniqueShortcutTarget(state)
            return state
        }
        let step = NotesRichStep(action: "export-pdf") { _, _ in true }
        let files = try NotesBridgeTemporaryFiles(
            directory: temporaryDirectoryURL, request: step.requestJSON(for: state), outputExtension: "pdf"
        )
        defer { files.remove() }
        try await controller.runShortcut(
            uuid: shortcutUUID, inputFiles: [files.request], outputURL: files.output,
            outputTypeUTI: "com.adobe.pdf", timeoutMilliseconds: shortcutDeadlineMilliseconds
        )
        let pdf = (try? Data(contentsOf: files.output)) ?? Data()
        guard pdf.starts(with: Data("%PDF".utf8)) else {
            let text = String(bytes: pdf.prefix(256), encoding: .utf8) ?? ""
            if text.contains(NotesShortcutsWorkflowGenerator.refusedStatus) { throw NotesErrors.shortcutRefused }
            throw SmithError(
                code: "notes_pdf_export_failed", message: "The helper Shortcut returned no PDF.",
                exitCode: .runtimeOrUncertainFailure, retrySafe: true
            )
        }
        try SmithPublishedFile.writeData(pdf, to: destination, overwrite: overwrite)
        return PDFPage(results: [NotesPDFExportReceipt(
            id: state.item.id, account: state.item.account, title: state.item.title,
            path: destination.path, bytesWritten: pdf.count
        )])
    }
}

private extension NotesSQLiteReader {
    func markdownCreatePlan(
        title: String?, body: String?, folder: String?, account: String?, defaultAccount: String?
    ) throws -> NotesMarkdownCreatePlan {
        let container = try container(account: account, folder: folder, defaultAccount: defaultAccount)
        guard container.owner.type == "icloud" else {
            throw NotesErrors.blocked(
                "markdown_account_unsupported", "Markdown Notes can be created only in an iCloud Notes Account."
            )
        }
        let highest = try snapshot.query("SELECT MAX(Z_PK) AS pk FROM \(NotesSchema.objectTable)").first?.int64("pk")
        let lines = (body ?? "").components(separatedBy: .newlines)
            .map(Self.plainMarkdownLine).filter { !$0.isEmpty }
        return NotesMarkdownCreatePlan(
            explicitTitle: title, expectedFragments: Array(lines.prefix(2)),
            accountKey: container.owner.primaryKey, highestKey: highest ?? 0,
            folderKey: container.folder?.primaryKey, folderCoreID: container.folder.map(coreID)
        )
    }

    /// Strips common Markdown decorations so a rendered Notes title or snippet can be matched safely.
    private static func plainMarkdownLine(_ raw: String) -> String {
        var line = NotesRichContent.headingText(raw)
        for prefix in ["- ", "* ", "+ ", "> "] where line.hasPrefix(prefix) {
            line = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        for marker in ["**", "__", "~~", "`", "*", "_"] {
            line = line.replacingOccurrences(of: marker, with: "")
        }
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// The one Note added to the account since the plan was made. An explicit `--title` must match; when no
    /// title was supplied, the rendered title or body must match the Markdown fragments that were sent.
    func createdNote(after plan: NotesMarkdownCreatePlan, in folderKey: Int64?) throws -> NotesCreatedNote? {
        var filter = NotesNoteFilter(accountKeys: [plan.accountKey], limit: 20)
        filter.conditions = [NotesSQLFragment(sql: "n.Z_PK > ?", bindings: [.integer(plan.highestKey)])]
        let added = try noteRows(filter).filter { folderKey == nil || $0.folderKey == folderKey }
        var candidates: [NotesNoteRow]
        if let explicitTitle = plan.explicitTitle {
            candidates = added.filter { $0.title == explicitTitle }
        } else {
            candidates = added.filter { row in
                guard !plan.expectedFragments.isEmpty else { return true }
                return matchesFragments(row, fragments: plan.expectedFragments)
            }
        }
        if plan.explicitTitle != nil, candidates.count > 1, !plan.expectedFragments.isEmpty {
            let narrowed = candidates.filter { matchesFragments($0, fragments: plan.expectedFragments) }
            if !narrowed.isEmpty { candidates = narrowed }
        }
        guard candidates.count == 1, let row = candidates.first else { return nil }
        var receipt = noteReceipt(row, action: "create")
        receipt.engine = "shortcuts"
        return NotesCreatedNote(
            coreDataID: schema.coreDataID(notePrimaryKey: row.primaryKey), folderKey: row.folderKey, receipt: receipt
        )
    }

    private func matchesFragments(_ row: NotesNoteRow, fragments: [String]) -> Bool {
        let haystack = [row.title, row.snippet ?? ""].joined(separator: "\n")
        if fragments.contains(where: { haystack.localizedCaseInsensitiveContains($0) }) { return true }
        guard let data = try? noteData(for: row.primaryKey),
              let body = try? renderedBody(data, for: row.primaryKey) else { return false }
        return fragments.contains(where: { body.plainText.localizedCaseInsensitiveContains($0) })
    }
}

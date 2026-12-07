import Darwin
import Foundation
import SmithCore

/// What a Markdown create resolved before dispatch, independent of the closed pre-write snapshot.
private struct NotesMarkdownCreatePlan: Sendable {
    var preview: NotesWriteReceipt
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
    /// verified move inside the same serialized block.
    public func createMarkdown(_ request: NotesCreateRequest) async throws -> WritePage {
        let markdown = NotesRichContent.markdownDocument(title: request.title, body: request.body)
        guard request.htmlBody == nil, !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NotesErrors.usage("invalid_markdown_body", "Supply a title or a Markdown body, without HTML.")
        }
        let targets = NotesWriteTargets(folder: request.folder)
        let account = defaultAccount
        let plan: @Sendable (Bool) throws -> NotesMarkdownCreatePlan = { requireWAL in
            try serviceConfiguration.withWriteReader(targets, requireWAL: requireWAL) {
                try $0.markdownCreatePlan(request, defaultAccount: account)
            }
        }
        if request.dryRun {
            return WritePage(outcome: SmithOutcome(dryRun: true), results: [try plan(false).preview])
        }
        let shortcutUUID = try await requireBridge([.createMarkdown])
        try await ensureNotesReady()
        return try await executor.runUncancelled {
            let start = clock.nowMilliseconds()
            let prepared = try plan(true)
            try await runCreateShortcut(shortcutUUID, markdown: markdown)
            var created = try await pollReadback("create") { try createdNote(prepared, in: nil) }
            var attempts = created.attempts
            if let folderKey = prepared.folderKey, let folderCoreID = prepared.folderCoreID,
               created.value.folderKey != folderKey {
                do {
                    try scriptingBridge.moveNote(
                        noteCoreDataID: created.value.coreDataID, destinationFolderCoreDataID: folderCoreID
                    )
                } catch {
                    throw NotesErrors.uncertain("create, \(created.value.receipt.id): the Note was not moved")
                }
                created = try await pollReadback("create, \(created.value.receipt.id)") {
                    try createdNote(prepared, in: folderKey)
                }
                attempts += created.attempts
            }
            var receipt = created.value.receipt
            receipt.elapsedMs = clock.nowMilliseconds() - start
            receipt.readbackAttempts = attempts
            return WritePage(outcome: SmithOutcome(), results: [receipt])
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
    }

    private func createdNote(_ plan: NotesMarkdownCreatePlan, in folderKey: Int64?) throws -> NotesCreatedNote? {
        try serviceConfiguration.withWriteReader(NotesWriteTargets(), requireWAL: true, checkPermissions: false) {
            try $0.createdNote(after: plan, in: folderKey)
        }
    }

    /// Read-only on the Note, so a shared Note exports; only a Locked Note is refused. The destination is
    /// checked before the Shortcut runs, and the PDF is published atomically.
    public func exportPDF(_ request: NotesExportPDFRequest) async throws -> PDFPage {
        let context = serviceConfiguration.exportValidationContext ?? SmithPathValidationContext()
        let destination = try SmithPathSafety.validatedOutputFile(
            request.outputPath, requireAbsolute: true, context: context
        )
        close(try SmithPathSafety.openOutputDirectory(destination.deletingLastPathComponent()))
        if !request.overwrite, FileManager.default.fileExists(atPath: destination.path) {
            throw SmithPublishErrorPolicy.standard.destinationExists(destination)
        }
        let target = NotesRichTarget(id: request.id, action: "export-pdf", ifRevision: nil, dryRun: false)
        try serviceConfiguration.withWriteReader(NotesWriteTargets(note: target.id), requireWAL: false) { reader in
            let row = try reader.note(matching: target.id)
            guard !row.isLocked else { throw NotesErrors.noteLocked }
        }
        let shortcutUUID = try await requireBridge([.exportPDF])
        try await ensureNotesReady()
        return try await executor.runUncancelled {
            let state = try serviceConfiguration.withWriteReader(
                NotesWriteTargets(note: target.id), requireWAL: true, checkPermissions: false
            ) {
                try $0.richState(target.id, action: target.action, guarding: .export)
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
                if text.contains(NotesShortcutsWorkflowGenerator.refusedMarker) { throw NotesErrors.shortcutRefused }
                throw SmithError(
                    code: "notes_pdf_export_failed", message: "The helper Shortcut returned no PDF.",
                    exitCode: .runtimeOrUncertainFailure, retrySafe: true
                )
            }
            try SmithPublishedFile.writeData(pdf, to: destination, overwrite: request.overwrite)
            return PDFPage(results: [NotesPDFExportReceipt(
                id: state.item.id, account: state.item.account, title: state.item.title,
                path: destination.path, bytesWritten: pdf.count
            )])
        }
    }
}

private extension NotesSQLiteReader {
    func markdownCreatePlan(_ request: NotesCreateRequest, defaultAccount: String?) throws -> NotesMarkdownCreatePlan {
        let container = try container(account: request.account, folder: request.folder, defaultAccount: defaultAccount)
        guard container.owner.type == "icloud" else {
            throw NotesErrors.blocked(
                "markdown_account_unsupported", "Markdown Notes can be created only in an iCloud Notes Account."
            )
        }
        let highest = try snapshot.query("SELECT MAX(Z_PK) AS pk FROM \(NotesSchema.objectTable)").first?.int64("pk")
        let lines = (request.body ?? "").components(separatedBy: .newlines)
            .map(Self.plainMarkdownLine).filter { !$0.isEmpty }
        let title = request.title ?? lines.first
        let expectedFragments = Array(lines.prefix(2))
        let preview = NotesWriteReceipt(
            id: "", account: container.owner.label, folderId: container.folder?.identifier,
            folderPath: container.folder?.path, title: title, action: "create", engine: "dryRun"
        )
        return NotesMarkdownCreatePlan(
            preview: preview, explicitTitle: request.title, expectedFragments: expectedFragments,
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

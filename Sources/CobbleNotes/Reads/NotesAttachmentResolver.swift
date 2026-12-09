// Local attachment path resolution adapted from sweetrb/apple-notes-mcp at
// 9afde30ad9e656059732df0fb6c9adc1482e5ee6 (MIT License, Copyright (c) 2025 Rob Sweet).
// Modified for Cobblesmith: Group Container lookup and atomic, collision-free batch export.

import Darwin
import Foundation
import SmithCore
import SmithSQLite
import SmithVision

/// A regular file inside the Notes Group Container.
struct NotesLocalFile {
    let url: URL
    let byteSize: Int64
    /// `true` for a rendering Notes made of the attachment rather than its original file.
    var isPreview = false
}

/// Finds the local file behind a **Note Attachment** inside the store root.
struct NotesAttachmentResolver {
    let storeRootURL: URL

    func localFile(
        for row: NotesAttachmentRow, accountIdentifier: String, cachedPreviews: [[String]: [String]]? = nil
    ) -> NotesLocalFile? {
        guard row.canHaveFile else { return nil }
        let bases = [["Accounts", accountIdentifier], []]
        for base in bases {
            for candidate in mediaCandidates(row, base: base) {
                if let file = regularFile(candidate) { return file }
            }
        }
        for base in bases {
            for folder in ["FallbackPDFs", "FallbackImages"] {
                if let file = firstFile(in: base + [folder, row.identifier]) { return preview(file) }
            }
            let previewDir = base + ["Previews"]
            let allPreviews = cachedPreviews?[previewDir] ?? names(in: previewDir)
            let previews = allPreviews.filter { $0.hasPrefix(row.identifier) }
            for name in previews {
                if let file = regularFile(previewDir + [name]) { return preview(file) }
            }
        }
        return nil
    }

    private func preview(_ file: NotesLocalFile) -> NotesLocalFile {
        var file = file
        file.isPreview = true
        return file
    }

    private func mediaCandidates(_ row: NotesAttachmentRow, base: [String]) -> [[String]] {
        guard let media = row.mediaIdentifier, let filename = row.filename, !filename.isEmpty else { return [] }
        var candidates: [[String]] = []
        if let generation = row.generation, !generation.isEmpty {
            candidates.append(base + ["Media", media, generation, filename])
        }
        candidates.append(base + ["Media", media, filename])
        return candidates
    }

    private func regularFile(_ components: [String]) -> NotesLocalFile? {
        guard let url = url(for: components) else { return nil }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return NotesLocalFile(url: url, byteSize: Int64(info.st_size))
    }

    /// The first file in a fallback folder: directly inside it, or one generation folder down.
    private func firstFile(in components: [String]) -> NotesLocalFile? {
        let entries = names(in: components)
        for name in entries {
            if let file = regularFile(components + [name]) { return file }
        }
        for name in entries {
            for child in names(in: components + [name]) {
                if let file = regularFile(components + [name, child]) { return file }
            }
        }
        return nil
    }

    func names(in components: [String]) -> [String] {
        guard let url = url(for: components) else { return [] }
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return entries.filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Identifiers and filenames come from the store, so none may step outside the store root.
    private func url(for components: [String]) -> URL? {
        guard !components.isEmpty, components.allSatisfy(Self.isSafeComponent) else { return nil }
        return components.reduce(storeRootURL) { $0.appendingPathComponent($1) }
    }

    private static func isSafeComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
}

extension NotesAttachmentRow {
    /// Tables and inline tokens live in the database only, so they never have a file to download.
    var canHaveFile: Bool {
        !isTable && !typeUTI.hasPrefix("com.apple.notes.inlinetextattachment")
    }
}

/// One attachment of an unlocked **Note** with the local file behind it, if any.
struct NotesAttachmentCandidate {
    let row: NotesAttachmentRow
    let noteId: String
    let account: String
    let file: NotesLocalFile?

    var filename: String? {
        row.filename.flatMap { $0.isEmpty ? nil : $0 } ?? file?.url.lastPathComponent
    }

    var summary: NotesAttachmentSummary {
        NotesAttachmentSummary(
            id: row.identifier, typeUti: row.typeUTI, title: row.title, filename: filename,
            localAvailable: file != nil, byteSize: file?.byteSize, ocrSummary: row.ocrSummary,
            handwritingText: row.handwritingSummary
        )
    }

    func inspectItem(extractedDocument: SmithRecognizedDocument?) -> NotesAttachmentInspectItem {
        NotesAttachmentInspectItem(
            id: row.identifier, noteId: noteId, account: account, typeUti: row.typeUTI, title: row.title,
            filename: filename, localAvailable: file != nil, byteSize: file?.byteSize,
            ocrSummary: row.ocrSummary, handwritingText: row.handwritingSummary,
            extractedDocument: extractedDocument
        )
    }
}

extension NotesSQLiteReader {
    /// The `ICAttachment` rows of one note. Mergeable data is read only for tables and audio recordings.
    func attachmentRows(for notePrimaryKey: Int64, includeMergeable: Bool) throws -> [NotesAttachmentRow] {
        let uti = schema.sql(.typeUTI, "a")
        let mergeable = includeMergeable
            ? """
              CASE WHEN \(uti) = '\(NotesAttachmentRow.tableUTI)' OR \(uti) LIKE '%audio%'
                   THEN \(schema.sql(.mergeableData, "a")) END
              """
            : "NULL"
        let rows = try snapshot.query("""
            SELECT a.ZIDENTIFIER AS identifier, \(uti) AS uti, \(schema.sql(.attachmentTitle, "a")) AS title,
                   \(schema.sql(.urlString, "a")) AS url, \(schema.sql(.ocrSummary, "a")) AS ocr,
                   \(schema.sql(.handwritingSummary, "a")) AS handwriting, \(mergeable) AS mergeable,
                   m.ZIDENTIFIER AS mediaIdentifier, \(schema.sql(.mediaFilename, "m")) AS filename,
                   \(schema.sql(.mediaGeneration, "m")) AS generation
            FROM \(NotesSchema.objectTable) a
            LEFT JOIN \(NotesSchema.objectTable) m
              ON m.Z_PK = \(schema.sql(.attachmentMedia, "a")) AND m.Z_ENT = \(schema.entity("ICMedia"))
            WHERE a.Z_ENT = \(schema.entity("ICAttachment")) AND \(schema.sql(.attachmentNote, "a")) = ?
              AND \(schema.live("a"))
            ORDER BY a.Z_PK
            """, [.integer(notePrimaryKey)])
        return rows.compactMap(NotesAttachmentRow.init)
    }

    func attachmentCandidates(_ rows: [NotesAttachmentRow], of note: NotesNoteRow) -> [NotesAttachmentCandidate] {
        let account = scope.account(primaryKey: note.accountKey)
        let resolver = NotesAttachmentResolver(storeRootURL: storeRootURL)
        var previewCache: [[String]: [String]] = [:]
        if let account, rows.contains(where: \.canHaveFile) {
            for base in [["Accounts", account.identifier], []] {
                let dir = base + ["Previews"]
                previewCache[dir] = resolver.names(in: dir)
            }
        }
        return rows.map { row in
            NotesAttachmentCandidate(
                row: row, noteId: note.identifier.uppercased(), account: account?.label ?? "",
                file: account.flatMap {
                    resolver.localFile(for: row, accountIdentifier: $0.identifier, cachedPreviews: previewCache)
                }
            )
        }
    }

    /// The attachments of one unlocked **Note**, or the single attachment `attachmentId` names.
    func attachmentCandidates(noteId: String, attachmentId: String?) throws -> [NotesAttachmentCandidate] {
        let note = try note(matching: noteId)
        guard !note.isLocked else { throw NotesErrors.noteLocked }
        var rows = try attachmentRows(for: note.primaryKey, includeMergeable: false)
        if let attachmentId = attachmentId?.trimmingCharacters(in: .whitespacesAndNewlines) {
            rows = rows.filter { $0.identifier.caseInsensitiveCompare(attachmentId) == .orderedSame }
            guard !rows.isEmpty else { throw NotesErrors.notFound("Note Attachment") }
        }
        return attachmentCandidates(rows, of: note)
    }
}

/// Streams attachment files out of the Notes container and publishes them atomically.
enum NotesAttachmentExporter {
    struct Plan {
        let candidate: NotesAttachmentCandidate
        let file: NotesLocalFile
        let destination: URL
    }

    struct Batch {
        let plans: [Plan]
        /// One entry per attachment skipped because it is only in iCloud.
        let warnings: [String]
    }

    /// Pairs each downloaded attachment with its own validated destination under `--out` or `--out-dir`.
    static func plans(
        for candidates: [NotesAttachmentCandidate], request: NotesAttachmentExportRequest,
        context: SmithPathValidationContext
    ) throws -> Batch {
        var local: [Plan] = []
        var warnings: [String] = []
        var reserved: Set<String> = []
        let directory = try request.outputDirectoryPath.map {
            try SmithPathSafety.validatedOutputDirectory($0, context: context)
        }
        for candidate in candidates {
            guard let file = candidate.file else {
                // A link card is only its URL, so it has nothing to download either.
                if candidate.row.canHaveFile, candidate.row.typeUTI != "public.url" {
                    warnings.append("Skipped attachment \(candidate.row.identifier): it is not downloaded.")
                }
                continue
            }
            let path: String
            if let directory {
                path = try reserveChild(for: candidate, in: directory, reserved: &reserved, context: context).path
            } else {
                path = request.outputFilePath ?? ""
            }
            let destination = try SmithPathSafety.validatedOutputFile(path, requireAbsolute: true, context: context)
            local.append(Plan(candidate: candidate, file: file, destination: destination))
        }
        guard !local.isEmpty else { throw NotesErrors.attachmentNotDownloaded }
        guard directory != nil || local.count == 1 else {
            throw NotesErrors.usage(
                "attachment_required", "Pass --attachment to export one attachment to --out, or use --out-dir."
            )
        }
        return Batch(plans: local, warnings: warnings)
    }

    /// The attachment's filename, else `<id>-<name>`, else `<id>-<stem>-2.<ext>` and up: the first one no
    /// earlier attachment of this batch holds.
    private static func reserveChild(
        for candidate: NotesAttachmentCandidate, in directory: URL, reserved: inout Set<String>,
        context: SmithPathValidationContext
    ) throws -> URL {
        let name = candidate.filename ?? candidate.row.identifier
        let prefixed = candidate.row.identifier + "-" + name
        let stem = (prefixed as NSString).deletingPathExtension
        let suffix = String(prefixed.dropFirst(stem.count))
        var proposed = name
        var number = 1
        while true {
            let child = try SmithPathSafety.childURL(in: directory, filename: proposed, policy: context.policy)
            // The default macOS volume ignores case and Unicode normalization.
            let key = child.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
            if reserved.insert(key).inserted { return child }
            proposed = number == 1 ? prefixed : "\(stem)-\(number)\(suffix)"
            number += 1
        }
    }

    /// Stages every file beside its destination, then publishes the batch with rollback on failure.
    static func publish(
        _ batch: Batch, overwrite: Bool
    ) throws -> SmithPage<EmptyOutcomeExtras, NotesAttachmentExportItem> {
        var stages: [SmithPublishedFile.Stage] = []
        var items: [NotesAttachmentExportItem] = []
        defer {
            for stage in stages { try? FileManager.default.removeItem(at: stage.temp) }
        }
        for plan in batch.plans {
            let directory = plan.destination.deletingLastPathComponent()
            close(try SmithPathSafety.openOutputDirectory(directory))
            let temp = try SmithPublishedFile.makeTemporaryFile(in: directory)
            stages.append(SmithPublishedFile.Stage(temp: temp, destination: plan.destination))
            items.append(NotesAttachmentExportItem(
                id: plan.candidate.row.identifier, noteId: plan.candidate.noteId, account: plan.candidate.account,
                typeUti: plan.candidate.row.typeUTI, path: plan.destination.path,
                bytesWritten: try copy(plan.file, to: temp), preview: plan.file.isPreview ? true : nil
            ))
        }
        let warnings = try SmithPublishedFile.commit(stages, overwrite: overwrite)
        return SmithPage(outcome: SmithOutcome(warnings: batch.warnings + warnings), results: items)
    }

    private static func copy(_ file: NotesLocalFile, to temp: URL) throws -> Int64 {
        let source = Darwin.open(file.url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard source >= 0 else { throw NotesErrors.attachmentNotDownloaded }
        defer { close(source) }
        let target = Darwin.open(temp.path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
        guard target >= 0 else { throw exportFailed() }
        defer { close(target) }
        var info = stat()
        guard fcopyfile(source, target, nil, copyfile_flags_t(COPYFILE_DATA)) == 0, fstat(target, &info) == 0 else {
            throw exportFailed()
        }
        return Int64(info.st_size)
    }

    private static func exportFailed() -> SmithError {
        SmithPublishErrorPolicy.standard.publishFailed(
            "Could not copy the attachment: \(String(cString: strerror(errno)))."
        )
    }
}

import Foundation
import SmithCore
import SmithVision
import UniformTypeIdentifiers

/// Configuration dependencies injected into `NotesService`.
public struct NotesServiceConfiguration: Sendable {
    public var storeRootURL: URL?
    public var config: SmithConfig
    public var scopeRule: ScopeDomainRule?
    public var environment: any SystemEnvironment
    public var visionExtractor: any DocumentVisionExtractor
    public var isNotesAppRunning: (@Sendable () -> Bool)?
    public var exportValidationContext: SmithPathValidationContext?

    public init(
        storeRootURL: URL? = nil,
        config: SmithConfig = .default,
        scopeRule: ScopeDomainRule? = nil,
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        visionExtractor: any DocumentVisionExtractor = LiveDocumentVisionExtractor(),
        isNotesAppRunning: (@Sendable () -> Bool)? = nil,
        exportValidationContext: SmithPathValidationContext? = nil
    ) {
        self.storeRootURL = storeRootURL
        self.config = config
        self.scopeRule = scopeRule
        self.environment = environment
        self.visionExtractor = visionExtractor
        self.isNotesAppRunning = isNotesAppRunning
        self.exportValidationContext = exportValidationContext
    }
}

/// Passive single-snapshot read facade for Apple Notes (`CobbleNotes`).
public struct NotesService: Sendable {
    public let configuration: NotesServiceConfiguration

    public init(_ configuration: NotesServiceConfiguration = .init()) {
        self.configuration = configuration
    }

    public func accounts() throws -> SmithPage<EmptyOutcomeExtras, NotesAccountItem> {
        try read { reader in
            let items = try reader.accountItems()
            return SmithPage(outcome: SmithOutcome(total: items.count), results: items)
        }
    }

    public func folders(
        account: String? = nil,
        includeTrashed: Bool = false
    ) throws -> SmithPage<EmptyOutcomeExtras, NotesFolderItem> {
        try read { reader in
            let items = try reader.folderItems(account: account, includeTrashed: includeTrashed)
            return SmithPage(outcome: SmithOutcome(total: items.count), results: items)
        }
    }

    public func list(
        _ query: NotesListQuery = .init()
    ) throws -> SmithPage<EmptyOutcomeExtras, NoteReadItem> {
        try read { try $0.list(query) }
    }

    public func get(
        id: String,
        view: OutputView = .full,
        wrapUntrusted: Bool = false
    ) throws -> SmithPage<EmptyOutcomeExtras, NoteReadItem> {
        try read { reader in
            let row = try reader.note(matching: id)
            // Refused on metadata alone, before the body or any attachment blob is read.
            guard !row.isLocked else { throw NotesErrors.noteLocked }
            var item = reader.item(for: row, view: view)
            var warnings: [String] = []
            if view == .full {
                warnings = try reader.hydrate(&item, from: row, wrapUntrusted: wrapUntrusted, failClosed: false)
            }
            return SmithPage(outcome: SmithOutcome(warnings: warnings), results: [item])
        }
    }

    public func search(
        _ query: NotesSearchQuery = .init()
    ) throws -> SmithPage<NotesSearchOutcomeExtras, NoteReadItem> {
        try read { try NotesSearchEngine(reader: $0).search(query) }
    }

    public func tags(account: String? = nil) throws -> SmithPage<EmptyOutcomeExtras, NotesTagItem> {
        try read { try NotesSearchEngine(reader: $0).tags(account: account) }
    }

    public func inspectAttachments(
        noteId: String,
        attachmentId: String? = nil,
        extractDocument: Bool = false
    ) async throws -> SmithPage<EmptyOutcomeExtras, NotesAttachmentInspectItem> {
        let candidates = try read { try $0.attachmentCandidates(noteId: noteId, attachmentId: attachmentId) }
        var items: [NotesAttachmentInspectItem] = []
        for candidate in candidates {
            var document: SmithRecognizedDocument?
            if extractDocument, attachmentId != nil || Self.isRecognizable(candidate) {
                guard let file = candidate.file else { throw NotesErrors.attachmentNotDownloaded }
                document = try await configuration.visionExtractor.extractDocument(from: file.url)
            }
            items.append(candidate.inspectItem(extractedDocument: document))
        }
        return SmithPage(results: items)
    }

    public func exportAttachments(
        _ request: NotesAttachmentExportRequest
    ) throws -> SmithPage<EmptyOutcomeExtras, NotesAttachmentExportItem> {
        let context = configuration.exportValidationContext ?? SmithPathValidationContext()
        // The destination is checked before the store is opened, so a refused path reads nothing.
        if let path = request.outputFilePath, request.outputDirectoryPath == nil {
            _ = try SmithPathSafety.validatedOutputFile(path, requireAbsolute: true, context: context)
        } else if let path = request.outputDirectoryPath, request.outputFilePath == nil {
            _ = try SmithPathSafety.validatedOutputDirectory(path, context: context)
        } else {
            throw NotesErrors.usage("invalid_export_destination", "Pass exactly one of --out or --out-dir.")
        }
        let batch = try read { reader in
            try NotesAttachmentExporter.plans(
                for: reader.attachmentCandidates(noteId: request.noteId, attachmentId: request.attachmentId),
                request: request, context: context
            )
        }
        return try NotesAttachmentExporter.publish(batch, overwrite: request.overwrite)
    }

    /// Runs `body` against one passive snapshot of the Notes store.
    private func read<T>(_ body: (NotesSQLiteReader) throws -> T) throws -> T {
        let locator = NotesStoreLocator(configuration)
        return try locator.withSnapshot { snapshot in
            try body(NotesSQLiteReader(
                snapshot: snapshot, configuration: configuration, storeRootURL: locator.storeRootURL
            ))
        }
    }

    /// Whether a whole-note `--extract-document` should hand this attachment's local file to Vision.
    private static func isRecognizable(_ candidate: NotesAttachmentCandidate) -> Bool {
        guard let file = candidate.file else { return false }
        let uti = candidate.row.typeUTI
        if let type = UTType(uti), type.conforms(to: .image) || type.conforms(to: .pdf) {
            return true
        }
        let previewBacked = uti.hasPrefix("com.apple.drawing")
            || uti == "com.apple.paper" || uti == "com.apple.notes.gallery"
        guard file.isPreview, previewBacked,
              let type = UTType(filenameExtension: file.url.pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .pdf)
    }
}

extension NotesSQLiteReader {
    /// Adds the decoded body of an unlocked **Note** to its metadata item for `--view full`.
    ///
    /// A table or **Embedded Transcript** that cannot be decoded throws `rich_content_protected` when
    /// `failClosed`, as preservation checks need. Otherwise it is left out and named in the returned warnings.
    @discardableResult
    func hydrate(
        _ item: inout NoteReadItem, from row: NotesNoteRow, wrapUntrusted: Bool, failClosed: Bool
    ) throws -> [String] {
        var warnings: [String] = []
        let attachments = try attachmentRows(for: row.primaryKey, includeMergeable: true)
        let summaries = attachmentCandidates(attachments, of: row).map(\.summary)
        item.attachments = summaries.isEmpty ? nil : summaries
        let transcripts = try Self.transcripts(in: attachments, failClosed: failClosed, warnings: &warnings)
        item.embeddedTranscripts = transcripts.isEmpty ? nil : transcripts.map { Self.fenced($0, wrapUntrusted) }
        let tables = try Self.tables(in: attachments, failClosed: failClosed, warnings: &warnings)
        guard let data = try noteData(for: row.primaryKey) else {
            // A legacy HTML-only Note has no protobuf body; any other Note without one is simply empty.
            if !row.hasLegacyHTML {
                item.markdown = Self.fenced("", wrapUntrusted)
                item.plainText = Self.fenced("", wrapUntrusted)
            }
            return warnings
        }
        let rendered = try renderedBody(data, for: row.primaryKey, tables: tables, attachments: attachments)
        guard let body = rendered else { throw NotesErrors.noteUnreadable }
        item.markdown = Self.fenced(body.markdown, wrapUntrusted)
        item.plainText = Self.fenced(body.plainText, wrapUntrusted)
        let checklists = body.checklists.map { Self.fenced($0, wrapUntrusted) }
        item.checklists = checklists.isEmpty ? nil : checklists
        item.hasChecklist = checklists.isEmpty ? nil : true
        let bodyTables = body.attachmentIdsInBody.compactMap { identifier in
            tables[identifier].map { rows in
                NotesTableItem(attachmentId: identifier, rows: rows.map { $0.map { Self.fenced($0, wrapUntrusted) } })
            }
        }
        item.tables = bodyTables.isEmpty ? nil : bodyTables
        item.tags = body.inlineHashtags.isEmpty ? nil : body.inlineHashtags
        let links = try linkItems(body.inlineLinks).map { Self.fenced($0, wrapUntrusted) }
        item.links = links.isEmpty ? nil : links
        return warnings
    }

    private static func transcripts(
        in attachments: [NotesAttachmentRow], failClosed: Bool, warnings: inout [String]
    ) throws -> [NotesEmbeddedTranscript] {
        var transcripts: [NotesEmbeddedTranscript] = []
        for attachment in attachments where attachment.isAudio {
            guard let data = attachment.mergeableData else { continue }
            do {
                transcripts.append(try NotesAudioTranscriptDecoder.decode(
                    mergeableData: data, attachmentId: attachment.identifier
                ))
            } catch {
                if failClosed { throw NotesErrors.richContentUndecodable }
                warnings.append("Omitted the Embedded Transcript of \(attachment.identifier): it could not be decoded.")
            }
        }
        return transcripts
    }

    /// Table grids keyed by uppercased attachment identifier.
    private static func tables(
        in attachments: [NotesAttachmentRow], failClosed: Bool, warnings: inout [String]
    ) throws -> [String: [[String]]] {
        var tableData: [String: Data] = [:]
        for attachment in attachments where attachment.isTable {
            tableData[attachment.identifier.uppercased()] = attachment.mergeableData
        }
        var tables: [String: [[String]]] = [:]
        for (identifier, data) in tableData.sorted(by: { $0.key < $1.key }) {
            do {
                tables[identifier] = try NotesTableDecoder.decode(
                    gzippedData: data, nestedTablesByAttachmentId: tableData
                ).rows
            } catch {
                if failClosed { throw NotesErrors.richContentUndecodable }
                warnings.append("Omitted table \(identifier): it could not be decoded.")
            }
        }
        return tables
    }

    private static func fenced(_ text: String, _ wrapUntrusted: Bool) -> String {
        wrapUntrusted ? SmithContentFence.wrap(text, tag: "untrusted-note-content") : text
    }

    private static func fenced(_ item: NotesChecklistItem, _ wrapUntrusted: Bool) -> NotesChecklistItem {
        NotesChecklistItem(
            id: item.id, text: fenced(item.text, wrapUntrusted), checked: item.checked, indent: item.indent ?? 0
        )
    }

    private static func fenced(_ link: NotesLinkItem, _ wrapUntrusted: Bool) -> NotesLinkItem {
        NotesLinkItem(
            kind: link.kind, url: link.url, text: link.text.map { fenced($0, wrapUntrusted) },
            targetNoteId: link.targetNoteId, status: link.status
        )
    }

    private static func fenced(
        _ transcript: NotesEmbeddedTranscript, _ wrapUntrusted: Bool
    ) -> NotesEmbeddedTranscript {
        guard wrapUntrusted else { return transcript }
        let segments = transcript.segments.map {
            NotesEmbeddedTranscriptSegment(
                text: fenced($0.text, true), start: $0.start, duration: $0.duration, speaker: $0.speaker
            )
        }
        return NotesEmbeddedTranscript(
            attachmentId: transcript.attachmentId, source: transcript.source,
            text: fenced(transcript.text, true), summary: transcript.summary,
            truncated: transcript.truncated == true, segments: segments
        )
    }
}

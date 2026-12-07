import Darwin
import Foundation
import SmithCore
import SmithVision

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
            if view == .full {
                try reader.hydrate(&item, from: row, wrapUntrusted: wrapUntrusted)
            }
            return SmithPage(results: [item])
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
        let locator = NotesStoreLocator(configuration)
        let candidates = try read { try $0.attachmentCandidates(noteId: noteId, attachmentId: attachmentId) }
        let resolver = NotesAttachmentResolver(storeRootURL: locator.storeRootURL)
        var items: [NotesAttachmentInspectItem] = []
        for candidate in candidates {
            var document: SmithRecognizedDocument?
            if extractDocument, attachmentId != nil || Self.isRecognizable(candidate) {
                guard let file = candidate.file else { throw NotesErrors.attachmentNotDownloaded }
                if let live = configuration.visionExtractor as? LiveDocumentVisionExtractor {
                    let data = try Self.readContainedAttachment(file, resolver: resolver)
                    document = try await live.extractDocument(from: data)
                } else {
                    document = try await configuration.visionExtractor.extractDocument(from: file.url)
                }
            }
            items.append(candidate.inspectItem(extractedDocument: document))
        }
        return SmithPage(results: items)
    }

    private static func readContainedAttachment(
        _ file: NotesLocalFile, resolver: NotesAttachmentResolver
    ) throws -> Data {
        guard let descriptor = resolver.open(file.components) else { throw NotesErrors.attachmentNotDownloaded }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw NotesErrors.attachmentNotDownloaded
        }
        let maxBytes = LiveDocumentVisionExtractor.maxFileBytes
        guard Int64(info.st_size) <= maxBytes else {
            throw SmithError(code: "vision_input_too_large", message: "The file exceeds the 32 MiB limit.",
                             exitCode: .usageError)
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw NotesErrors.attachmentNotDownloaded }
            if count == 0 { break }
            guard Int64(data.count + count) <= maxBytes else {
                throw SmithError(code: "vision_input_too_large", message: "The file exceeds the 32 MiB limit.",
                                 exitCode: .usageError)
            }
            data.append(buffer, count: count)
        }
        return data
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
        let locator = NotesStoreLocator(configuration)
        let plans = try read { reader in
            try NotesAttachmentExporter.plans(
                for: reader.attachmentCandidates(noteId: request.noteId, attachmentId: request.attachmentId),
                request: request, context: context
            )
        }
        return try NotesAttachmentExporter.publish(
            plans, overwrite: request.overwrite, storeRootURL: locator.storeRootURL
        )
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
        let recognizable: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "bmp", "pdf"]
        return recognizable.contains(file.url.pathExtension.lowercased())
    }
}

extension NotesSQLiteReader {
    /// Adds the decoded body of an unlocked **Note** to its metadata item for `--view full`.
    func hydrate(_ item: inout NoteReadItem, from row: NotesNoteRow, wrapUntrusted: Bool) throws {
        let attachments = try attachmentRows(for: row.primaryKey, includeMergeable: true)
        let summaries = attachmentCandidates(attachments, of: row).map(\.summary)
        item.attachments = summaries.isEmpty ? nil : summaries
        let transcripts = attachments.filter(\.isAudio).compactMap { attachment in
            attachment.mergeableData.flatMap {
                try? NotesAudioTranscriptDecoder.decode(mergeableData: $0, attachmentId: attachment.identifier)
            }
        }
        item.embeddedTranscripts = transcripts.isEmpty ? nil : transcripts.map { Self.fenced($0, wrapUntrusted) }

        var tableData: [String: Data] = [:]
        for attachment in attachments where attachment.isTable {
            tableData[attachment.identifier.uppercased()] = attachment.mergeableData
        }
        var tables: [String: [[String]]] = [:]
        for (identifier, data) in tableData {
            tables[identifier] = try? NotesTableDecoder.decode(
                gzippedData: data, nestedTablesByAttachmentId: tableData
            ).rows
        }
        guard let data = try noteData(for: row.primaryKey) else {
            // A legacy HTML-only Note has no protobuf body; any other Note without one is simply empty.
            if !row.hasLegacyHTML {
                item.markdown = Self.fenced("", wrapUntrusted)
                item.plainText = Self.fenced("", wrapUntrusted)
            }
            return
        }
        let rendered = try renderedBody(data, for: row.primaryKey, tables: tables, attachments: attachments)
        guard let body = rendered else { throw NotesErrors.noteUnreadable }
        item.markdown = Self.fenced(body.markdown, wrapUntrusted)
        item.plainText = Self.fenced(body.plainText, wrapUntrusted)
        item.checklists = body.checklists.isEmpty ? nil : body.checklists
        item.hasChecklist = body.checklists.isEmpty ? nil : true
        let bodyTables = body.attachmentIdsInBody.compactMap { identifier in
            tables[identifier].map { NotesTableItem(attachmentId: identifier, rows: $0) }
        }
        item.tables = bodyTables.isEmpty ? nil : bodyTables
        item.tags = body.inlineHashtags.isEmpty ? nil : body.inlineHashtags
        let links = try linkItems(body.inlineLinks)
        item.links = links.isEmpty ? nil : links
    }

    private static func fenced(_ text: String, _ wrapUntrusted: Bool) -> String {
        wrapUntrusted ? SmithContentFence.wrap(text, tag: "untrusted-note-content") : text
    }

    private static func fenced(
        _ transcript: NotesEmbeddedTranscript, _ wrapUntrusted: Bool
    ) -> NotesEmbeddedTranscript {
        guard wrapUntrusted else { return transcript }
        return NotesEmbeddedTranscript(
            attachmentId: transcript.attachmentId, source: transcript.source,
            text: fenced(transcript.text, true), summary: transcript.summary,
            truncated: transcript.truncated == true, segments: transcript.segments
        )
    }
}

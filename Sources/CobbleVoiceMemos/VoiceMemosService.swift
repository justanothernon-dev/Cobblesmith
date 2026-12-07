import Foundation
import SmithCore
import SmithMLContract
import UniformTypeIdentifiers

/// Read-only Voice Memos browse, search, embedded transcript, and export service.
public struct VoiceMemosService: Sendable {
    public let store: any VoiceMemosStore

    public init(store: any VoiceMemosStore) {
        self.store = store
    }

    public func list(filter: VoiceMemoListFilter = .init()) async throws -> [VoiceMemoSummary] {
        try await store.listRecordings(filter: filter).map { record in
            VoiceMemoSummary(
                id: record.id, uniqueId: filter.view == .full ? record.uniqueId : nil,
                title: record.title, date: record.date,
                duration: record.duration, folder: record.folder, deleted: record.isDeleted, local: record.isLocal,
                hasEmbeddedTranscript: record.hasEmbeddedTranscript
            )
        }
    }

    public func search(
        query: String,
        limit: Int? = VoiceMemoListFilter.defaultLimit,
        all: Bool = false,
        view: OutputView = .summary
    ) async throws -> [VoiceMemoSummary] {
        try await search(query: query, filter: VoiceMemoListFilter(limit: limit, all: all, view: view))
    }

    public func search(
        query: String,
        filter: VoiceMemoListFilter
    ) async throws -> [VoiceMemoSummary] {
        try await list(filter: VoiceMemoListFilter(
            folder: filter.folder, since: filter.since, includeDeleted: filter.includeDeleted,
            limit: filter.limit, all: filter.all, query: query, view: filter.view
        ))
    }

    public func transcript(for id: String, view: OutputView = .full) async throws -> VoiceMemoTranscriptResult {
        let record = try await store.recording(matchingID: id)
        guard record.isLocal else { throw Self.iCloudOnly(id: id) }
        guard let result = try await store.embeddedTranscript(for: record.id) else {
            throw SmithError(
                code: "transcript_unavailable",
                message: "Voice Memo '\(record.title)' has no embedded Apple transcript.",
                exitCode: .notFound,
                hint: "Run cobble transcribe --memo \(record.id) to transcribe locally with Parakeet Ultra."
            )
        }
        return VoiceMemoTranscriptResult(
            id: result.id, title: result.title, source: "apple_tsrp", locale: result.locale,
            text: result.text, segments: view == .full ? (result.segments ?? []) : nil
        )
    }

    public func exportAudio(for id: String, to destinationURL: URL) async throws -> VoiceMemoExportResult {
        let record = try await store.recording(matchingID: id)
        guard record.isLocal, let source = record.localAudioURL?.resolvingSymlinksInPath(),
              let size = Self.audioSize(at: source) else {
            throw Self.iCloudOnly(id: id)
        }

        let files = FileManager.default
        let requested = destinationURL.standardizedFileURL
        var isDirectory: ObjCBool = false
        files.fileExists(atPath: requested.path, isDirectory: &isDirectory)
        let destination = isDirectory.boolValue ? requested.appendingPathComponent(source.lastPathComponent) : requested
        let parent = destination.deletingLastPathComponent()
        let protectedRoots = store.recordingsDirectory.map { [$0] } ?? []
        try TranscriptExporter.ensureSafeWriteDestination(destination, protectedRoots: protectedRoots)
        guard destination.standardizedFileURL.resolvingSymlinksInPath().path != source.path,
              !isInRecordingsDirectory(parent) else {
            throw Self.overwriteRefused(at: destination)
        }
        do {
            try files.createDirectory(at: parent, withIntermediateDirectories: true)
            try files.copyItem(at: source, to: destination)
        } catch CocoaError.fileWriteFileExists {
            throw Self.overwriteRefused(at: destination)
        } catch {
            if Self.audioSize(at: source) == nil { throw Self.iCloudOnly(id: id) }
            throw SmithError(
                code: "export_failed",
                message: "Could not export to \(destination.path). \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Check that the destination folder is writable and has space for the recording."
            )
        }
        let mimeType = UTType(filenameExtension: source.pathExtension, conformingTo: .audio)?.preferredMIMEType
        return VoiceMemoExportResult(
            id: record.id, title: record.title, saved: destination.path,
            bytes: Self.audioSize(at: destination) ?? size,
            mimeType: mimeType ?? (source.pathExtension.lowercased() == "qta" ? "audio/x-quicktime" : nil)
        )
    }

    func isInRecordingsDirectory(_ directory: URL) -> Bool {
        guard let root = store.recordingsDirectory?.resolvingSymlinksInPath() else { return false }
        let rootID = try? root.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        // Resolve the closest existing ancestor so aliases are recognized even with missing descendants.
        var path = directory.standardizedFileURL.path
        while path != "/", !FileManager.default.fileExists(atPath: path) {
            path = (path as NSString).deletingLastPathComponent
        }
        path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        while path != "/" && !path.isEmpty {
            if path == root.path { return true }
            let ancestor = URL(fileURLWithPath: path)
            if let rootID, let identifier = try? ancestor.resourceValues(forKeys: [.fileResourceIdentifierKey])
                .fileResourceIdentifier, rootID.isEqual(identifier) {
                return true
            }
            path = (path as NSString).deletingLastPathComponent
        }
        return false
    }

    private static func audioSize(at url: URL) -> Int? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values?.isRegularFile == true, let size = values?.fileSize, size > 0 else { return nil }
        return size
    }

    static func iCloudOnly(id: String) -> SmithError {
        SmithError(
            code: "icloud_only", message: "The audio file for Voice Memo '\(id)' is unavailable on this Mac.",
            exitCode: .notFound, remediation: "Open Voice Memos, download the recording to this Mac, and retry."
        )
    }

    static func overwriteRefused(at destination: URL) -> SmithError {
        SmithError(
            code: "overwrite_refused",
            message: "Export requires a new file outside the Voice Memos library. Cannot write to \(destination.path).",
            exitCode: .usageError
        )
    }
}

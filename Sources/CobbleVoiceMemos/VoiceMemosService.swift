import Foundation
import SmithCore
import SmithMLContract
import UniformTypeIdentifiers

/// Read-only Voice Memos browse, get, and export service.
public struct VoiceMemosService: Sendable {
    public let store: any VoiceMemosStore

    public init(store: any VoiceMemosStore) {
        self.store = store
    }

    public func list(filter: VoiceMemoListFilter = .init()) async throws -> [VoiceMemoSummary] {
        try await store.listRecordings(filter: filter).map { record in
            VoiceMemoSummary(
                id: record.id, title: record.title, date: record.date,
                durationSeconds: record.duration, folder: record.folder, deleted: record.isDeleted,
                local: record.isLocal, hasTranscript: record.hasEmbeddedTranscript
            )
        }
    }

    public func get(id: String) async throws -> VoiceMemoDetail {
        let record = try await store.recording(matchingID: id)
        let embeddedText: String?
        if record.isLocal {
            let raw = try await store.embeddedTranscript(for: record.id)
            embeddedText = (raw?.isEmpty == false) ? raw : nil
        } else {
            embeddedText = nil
        }
        let hasTranscript: Bool? = embeddedText != nil ? true : record.hasEmbeddedTranscript
        return VoiceMemoDetail(
            id: record.id,
            title: record.title,
            date: record.date,
            durationSeconds: record.duration,
            folder: record.folder,
            deleted: record.isDeleted,
            local: record.isLocal,
            hasTranscript: hasTranscript,
            transcript: embeddedText
        )
    }

    public func exportAudio(
        for id: String,
        to destinationURL: URL? = nil,
        temporaryRoot: URL = FileManager.default.temporaryDirectory
    ) async throws -> VoiceMemoExportResult {
        let record = try await store.recording(matchingID: id)
        guard record.isLocal, let source = record.localAudioURL?.resolvingSymlinksInPath(),
              let size = Self.audioSize(at: source) else {
            throw Self.iCloudOnly(id: id)
        }

        let files = FileManager.default
        let isDefaultTemp = destinationURL == nil
        let destination = try Self.resolveExportDestination(
            destinationURL, record: record, source: source, temporaryRoot: temporaryRoot
        )
        let parent = destination.deletingLastPathComponent()
        let protectedRoots = store.recordingsDirectory.map { [$0] } ?? []
        try TranscriptExporter.ensureSafeWriteDestination(destination, protectedRoots: protectedRoots)
        guard destination.standardizedFileURL.resolvingSymlinksInPath().path != source.path,
              !isInRecordingsDirectory(parent) else {
            throw Self.overwriteRefused(at: destination)
        }
        try Self.copyExportFile(from: source, to: destination, isDefaultTemp: isDefaultTemp, id: id)
        let mimeType = UTType(filenameExtension: source.pathExtension, conformingTo: .audio)?.preferredMIMEType
        return VoiceMemoExportResult(
            id: record.id, title: record.title, path: destination.path,
            bytes: Self.audioSize(at: destination) ?? size,
            mimeType: mimeType ?? (source.pathExtension.lowercased() == "qta" ? "audio/x-quicktime" : nil)
        )
    }

    private static func resolveExportDestination(
        _ destinationURL: URL?, record: VoiceMemoRecord, source: URL, temporaryRoot: URL
    ) throws -> URL {
        guard let destinationURL else {
            return try defaultExportURL(for: record, source: source, temporaryRoot: temporaryRoot)
        }
        let requested = destinationURL.standardizedFileURL
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: requested.path, isDirectory: &isDirectory)
        return isDirectory.boolValue ? requested.appendingPathComponent(source.lastPathComponent) : requested
    }

    private static func copyExportFile(from source: URL, to destination: URL, isDefaultTemp: Bool, id: String) throws {
        let files = FileManager.default
        let parent = destination.deletingLastPathComponent()
        do {
            if isDefaultTemp {
                try files.createDirectory(
                    at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
                )
                if files.fileExists(atPath: destination.path) {
                    try files.removeItem(at: destination)
                }
            } else {
                try files.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try files.copyItem(at: source, to: destination)
        } catch CocoaError.fileWriteFileExists {
            throw overwriteRefused(at: destination)
        } catch {
            if audioSize(at: source) == nil { throw iCloudOnly(id: id) }
            throw SmithError(
                code: "export_failed",
                message: "Could not export to \(destination.path). \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Check that the destination folder is writable and has space for the recording."
            )
        }
    }

    static func defaultExportURL(
        for record: VoiceMemoRecord,
        source: URL,
        temporaryRoot: URL = FileManager.default.temporaryDirectory
    ) throws -> URL {
        let directory = temporaryRoot.appendingPathComponent("cobble-memos", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw SmithError(
                code: "export_failed",
                message: "Could not create \(directory.path): \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        let ext = source.pathExtension.isEmpty ? "m4a" : source.pathExtension
        let stem = Self.sanitizedTitle(record.title)
        return directory.appendingPathComponent("\(record.id)-\(stem).\(ext)").standardizedFileURL
    }

    static func sanitizedTitle(_ title: String) -> String {
        let allowed = CharacterSet.alphanumerics
        var mapped = ""
        var lastWasDash = false
        for scalar in title.unicodeScalars {
            if allowed.contains(scalar) {
                mapped.append(Character(scalar))
                lastWasDash = false
            } else if !lastWasDash {
                mapped.append("-")
                lastWasDash = true
            }
        }
        let trimmed = mapped.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "memo" : String(trimmed.prefix(64))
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

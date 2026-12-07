import Foundation
import SmithCore
import SmithMLContract

/// A Voice Memo's audio copied out of the library so a process without Voice Memos access can read it.
public struct StagedVoiceMemo: Codable, Sendable, Equatable {
    public let stagedPath: String
    public let tempDir: String
    public let memo: VoiceMemoSummary

    public init(stagedPath: String, tempDir: String, memo: VoiceMemoSummary) {
        self.stagedPath = stagedPath
        self.tempDir = tempDir
        self.memo = memo
    }
}

/// Copies one downloaded Voice Memo into an owner-only temporary directory. The caller removes `tempDir`.
public struct VoiceMemoStagingService: Sendable {
    /// Every staging directory's name starts with this, so a caller can check a path before removing it.
    public static let directoryPrefix = "cobble-memo-stage-"

    public let store: any VoiceMemosStore
    public let temporaryRoot: URL

    public init(store: any VoiceMemosStore, temporaryRoot: URL = FileManager.default.temporaryDirectory) {
        self.store = store
        self.temporaryRoot = temporaryRoot
    }

    public func stage(matching queryOrID: String) async throws -> StagedVoiceMemo {
        let record = try await TranscriptionService.resolveMemo(queryOrID, store: store)
        guard let audioURL = try await TranscriptionService.localAudioURL(of: record, store: store) else {
            throw Self.iCloudOnly(id: record.id)
        }
        let source = audioURL.resolvingSymlinksInPath()
        let files = FileManager.default
        let directory = temporaryRoot.appendingPathComponent(
            Self.directoryPrefix + UUID().uuidString, isDirectory: true
        )
        let staged = directory.appendingPathComponent(source.lastPathComponent)
        do {
            try files.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
            try files.copyItem(at: source, to: staged)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
        } catch {
            try? files.removeItem(at: directory)
            // The recording can be evicted to iCloud between the lookup and the copy.
            if !files.fileExists(atPath: source.path) { throw Self.iCloudOnly(id: record.id) }
            throw SmithError(
                code: "voice_memo_stage_failed",
                message: "Could not stage Voice Memo '\(record.id)' for transcription. \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Check that the temporary directory is writable and has space for the recording."
            )
        }
        return StagedVoiceMemo(
            stagedPath: staged.path,
            tempDir: directory.path,
            memo: VoiceMemoSummary(
                id: record.id, uniqueId: record.uniqueId, title: record.title, date: record.date,
                duration: record.duration, folder: record.folder, deleted: record.isDeleted, local: true,
                hasEmbeddedTranscript: record.hasEmbeddedTranscript
            )
        )
    }

    static func iCloudOnly(id: String) -> SmithError {
        SmithError(
            code: "voice_memo_icloud_only",
            message: "The audio file for Voice Memo '\(id)' is unavailable on this Mac.",
            exitCode: .notFound,
            remediation: "Open Voice Memos, download the recording to this Mac, and retry.",
            retrySafe: false
        )
    }
}

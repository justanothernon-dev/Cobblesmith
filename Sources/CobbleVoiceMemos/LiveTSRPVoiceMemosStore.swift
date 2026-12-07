import Foundation
import SmithCore
import SmithMLContract
import TSRP

/// Reads the Voice Memos database and audio through TSRP's read-only store.
public struct LiveTSRPVoiceMemosStore: VoiceMemosStore {
    private let store: Store

    public var recordingsDirectory: URL? { store.root }

    public init(root: URL = Store.defaultRoot) {
        store = Store(root: root)
    }

    public func listRecordings(filter: VoiceMemoListFilter) async throws -> [VoiceMemoRecord] {
        do {
            let limit = filter.all ? Int.max : (filter.limit ?? Int.max)
            guard limit > 0 else { throw VoiceMemosError.invalidLimit(limit) }
            let queryMatchesUntitled = filter.query.map { query in
                let needle = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                return !needle.isEmpty && "untitled recording".contains(needle)
            } ?? false
            var request = Recording.FetchRequest(
                query: queryMatchesUntitled ? nil : filter.query, startDate: filter.since,
                scope: filter.includeDeleted ? .recentlyDeleted : .library,
                limit: queryMatchesUntitled ? Int.max : limit
            )
            if let nameOrID = filter.folder, !nameOrID.isEmpty {
                let folders = try await store.folders()
                let numericID = Int64(nameOrID)
                let folder = folders.first { $0.id.rawValue == numericID } ?? folders.first {
                    $0.name?.compare(nameOrID, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                }
                guard let folder else { return [] }
                request.folder = folder.id
            }

            let result = try await store.search(request)
            let needle = filter.query?.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            var records: [VoiceMemoRecord] = []
            for recording in result.recordings {
                try Task.checkCancellation()
                if queryMatchesUntitled, let needle {
                    let displayedTitle = recording.title ?? "Untitled Recording"
                    let haystack = displayedTitle.folding(
                        options: [.caseInsensitive, .diacriticInsensitive], locale: .current
                    )
                    guard haystack.contains(needle) else { continue }
                }
                records.append(await makeRecord(recording))
                if records.count >= limit { break }
            }
            return records
        } catch let error as VoiceMemosError {
            throw Self.mapError(error)
        }
    }

    public func recording(matchingID id: String) async throws -> VoiceMemoRecord {
        await makeRecord(try await findRecording(id))
    }

    public func embeddedTranscript(for id: String) async throws -> VoiceMemoTranscriptResult? {
        let recording = try await findRecording(id)
        do {
            guard let transcript = try await store.transcript(for: recording) else { return nil }
            return VoiceMemoTranscriptResult(
                id: recording.id.description, title: recording.title, locale: transcript.locale?.identifier,
                text: transcript.text,
                segments: transcript.segments.compactMap { segment in
                    guard let range = segment.timeRange else { return nil }
                    return TranscriptSegment(start: range.lowerBound, end: range.upperBound, text: segment.text)
                }
            )
        } catch let error as VoiceMemosError {
            throw Self.mapError(error)
        }
    }

    public func localAudioURL(for id: String) async throws -> URL? {
        await store.audioFile(for: try await findRecording(id))?.url
    }

    private func makeRecord(_ recording: Recording) async -> VoiceMemoRecord {
        let audio = await store.audioFile(for: recording)
        return VoiceMemoRecord(
            id: recording.id.description, uniqueId: recording.uniqueID,
            title: recording.title ?? "Untitled Recording", date: recording.date,
            duration: recording.duration, folder: recording.folder?.name, isDeleted: recording.isRecentlyDeleted,
            localAudioURL: audio?.url, localAudioSize: audio?.size, hasEmbeddedTranscript: audio?.hasTranscript
        )
    }

    private func findRecording(_ id: String) async throws -> Recording {
        do {
            if let numericID = Recording.ID(id) {
                return try await store.recording(for: numericID)
            }
            if let uniqueID = UUID(uuidString: id) {
                for scope in [Recording.FetchRequest.Scope.library, .recentlyDeleted] {
                    var request = Recording.FetchRequest(scope: scope, limit: 100)
                    repeat {
                        let page = try await store.search(request)
                        if let match = page.recordings.first(where: {
                            $0.uniqueID.flatMap(UUID.init(uuidString:)) == uniqueID
                        }) {
                            return match
                        }
                        request.cursor = page.nextCursor
                    } while request.cursor != nil
                }
            }
        } catch let error as VoiceMemosError {
            throw Self.mapError(error)
        }
        throw SmithError(code: "not_found", message: "No recording has the identifier \(id).", exitCode: .notFound)
    }

    static func mapError(_ error: VoiceMemosError) -> SmithError {
        let message = error.localizedDescription
        switch error {
        case .storeNotReadable:
            return SmithError(
                code: "permission_denied", message: message, exitCode: .permissionOrGuardBlocked,
                missingPermission: "full_disk_access",
                remediation: "Grant Full Disk Access to Cobblesmith.app, or to the calling terminal "
                    + "when using --direct."
            )
        case .storeNotFound:
            return SmithError(
                code: "voice_memos_not_found", message: message, exitCode: .notFound,
                remediation: "Open Voice Memos to set up or sync the library on this Mac, then retry."
            )
        case .recordingNotFound:
            return SmithError(code: "not_found", message: message, exitCode: .notFound)
        case .audioFileNotFound(let id):
            return VoiceMemosService.iCloudOnly(id: id.description)
        case .invalidLimit:
            return SmithError(code: "usage_error", message: message, exitCode: .usageError)
        case .unsupportedSchema, .databaseBusy, .timedOut, .queryFailed, .malformedAudioFile, .malformedTranscript:
            return mapReadError(error)
        }
    }

    private static func mapReadError(_ error: VoiceMemosError) -> SmithError {
        let code: String
        let remediation: String
        switch error {
        case .unsupportedSchema:
            code = "unsupported_schema"
            remediation = "Check for an updated version of Cobblesmith."
        case .databaseBusy:
            code = "database_busy"
            remediation = "Wait for Voice Memos to finish syncing and retry."
        case .timedOut:
            code = "timed_out"
            remediation = "Retry with a smaller --limit or a more specific search."
        case .queryFailed:
            code = "query_failed"
            remediation = "Check that the library opens in Voice Memos, then retry."
        case .malformedAudioFile:
            code = "malformed_audio_file"
            remediation = "Check that the recording plays in Voice Memos."
        case .malformedTranscript:
            code = "malformed_transcript"
            remediation = "Open the transcript in Voice Memos or transcribe the audio locally."
        default:
            code = "voice_memos_read_failed"
            remediation = "Check that the library opens in Voice Memos, then retry."
        }
        return SmithError(
            code: code, message: error.localizedDescription, exitCode: .runtimeOrUncertainFailure,
            remediation: remediation
        )
    }
}

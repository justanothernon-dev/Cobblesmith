import Foundation
import SmithCore
import SmithMLContract

public extension TranscriptionService {
    /// Resolves one Voice Memo read-only by identifier or title, then transcribes its local audio with the
    /// same flag, spill, and export behavior as a local file.
    func transcribeMemo(
        matching queryOrID: String,
        store: any VoiceMemosStore,
        options: TranscriptionOptions = .init()
    ) async throws -> TranscriptionResultItem {
        let record = try await Self.resolveMemo(queryOrID, store: store)
        guard let audioURL = try await Self.localAudioURL(of: record, store: store) else {
            throw VoiceMemosService.iCloudOnly(id: record.id)
        }
        return try await transcribeResolvedAudio(
            at: audioURL,
            source: TranscriptionSourceLabel(memoId: record.id, title: record.title),
            options: options,
            protectedRoots: store.recordingsDirectory.map { [$0] } ?? []
        )
    }
}

extension TranscriptionService {
    static func resolveMemo(_ queryOrID: String, store: any VoiceMemosStore) async throws -> VoiceMemoRecord {
        let trimmed = queryOrID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SmithError(code: "usage_error", message: "--memo needs an ID or title.", exitCode: .usageError)
        }
        do {
            return try await store.recording(matchingID: trimmed)
        } catch let error as SmithError where error.code == "not_found" {
            // Not an identifier: fall through to title search.
        }
        let needle = normalize(trimmed)
        let matches = try await store.listRecordings(filter: VoiceMemoListFilter(all: true, query: trimmed))
            .filter { normalize($0.title).contains(needle) }
        let exact = matches.filter { normalize($0.title) == needle }
        let chosen = exact.isEmpty ? matches : exact
        guard chosen.count <= 1 else {
            throw SmithError(
                code: "ambiguous_target",
                message: "\(chosen.count) Voice Memos match '\(trimmed)'. Pass one candidate's id to --memo.",
                exitCode: .ambiguousTarget,
                candidates: chosen.map {
                    SmithCandidate(id: $0.id, title: $0.title, date: $0.date, duration: $0.duration, local: $0.isLocal)
                }
            )
        }
        guard let record = chosen.first else {
            throw SmithError(
                code: "not_found", message: "No Voice Memo matches '\(trimmed)'.", exitCode: .notFound,
                hint: "Run cobble memos list --query to find the recording's id."
            )
        }
        return record
    }

    /// The recording's audio file when it is downloaded to this Mac, or `nil` when it is offloaded to iCloud.
    static func localAudioURL(of record: VoiceMemoRecord, store: any VoiceMemosStore) async throws -> URL? {
        guard record.isLocal, let audioURL = try await store.localAudioURL(for: record.id),
              hasAudio(at: audioURL) else {
            return nil
        }
        return audioURL
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func hasAudio(at url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
    }
}

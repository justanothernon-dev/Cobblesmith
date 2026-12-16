import CobbleVoiceMemos
import Foundation
import SmithCore
import SmithMLContract

/// Deterministic fixture `VoiceMemosStore` for testing Voice Memos workflows without Full Disk Access.
package final class FixtureVoiceMemosStore: VoiceMemosStore, @unchecked Sendable {
    private let records: [VoiceMemoRecord]
    private let transcripts: [String: VoiceMemoEmbeddedTranscript]

    package init(
        records: [VoiceMemoRecord],
        transcripts: [String: String] = [:],
        transcriptSegments: [String: [TranscriptSegment]] = [:]
    ) {
        self.records = records
        self.transcripts = transcripts.mapValues { text in
            VoiceMemoEmbeddedTranscript(text: text)
        }.merging(transcriptSegments.mapValues { segments in
            VoiceMemoEmbeddedTranscript(text: segments.map(\.text).joined(separator: " "), segments: segments)
        }) { existing, timed in
            VoiceMemoEmbeddedTranscript(text: existing.text, segments: timed.segments)
        }
    }

    package func listRecordings(filter: VoiceMemoListFilter) async throws -> [VoiceMemoRecord] {
        var matches = records.filter { record in
            record.isDeleted == filter.includeDeleted
        }
        if let folder = filter.folder, !folder.isEmpty {
            let target = Self.normalize(folder)
            matches = matches.filter { record in
                record.folder.map { Self.normalize($0) == target } ?? false
            }
        }
        if let since = filter.since {
            matches = matches.filter { record in
                guard let date = record.date else { return false }
                return date >= since
            }
        }
        if let query = filter.query, !query.isEmpty {
            let needle = Self.normalize(query)
            matches = matches.filter { Self.normalize($0.title).contains(needle) }
        }
        if !filter.all, let limit = filter.limit, limit > 0 {
            matches = Array(matches.prefix(limit))
        }
        return matches
    }

    package func recording(matchingID id: String) async throws -> VoiceMemoRecord {
        if let found = records.first(where: { $0.id == id || $0.uniqueId == id }) {
            return found
        }
        throw SmithError(
            code: "not_found",
            message: "No Voice Memo found with identifier '\(id)'.",
            exitCode: .notFound
        )
    }

    package func embeddedTranscript(for id: String) async throws -> VoiceMemoEmbeddedTranscript? {
        let record = try await recording(matchingID: id)
        guard record.isLocal else {
            throw SmithError(
                code: "icloud_only",
                message: "Voice Memo '\(record.title)' is only in iCloud and has no local audio file on this Mac.",
                exitCode: .notFound,
                remediation: "Open Voice Memos, download the recording to this Mac, and retry."
            )
        }
        return transcripts[record.id]
    }

    package func localAudioURL(for id: String) async throws -> URL? {
        let record = try await recording(matchingID: id)
        guard let url = record.localAudioURL,
              let size = record.localAudioSize,
              size > 0,
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return url
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
}

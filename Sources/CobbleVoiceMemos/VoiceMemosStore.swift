import Foundation

/// Seam abstracting strictly read-only access to Apple Voice Memos via TSRP.
public protocol VoiceMemosStore: Sendable {
    /// The library directory to keep out of export destinations, when backed by a library on disk.
    var recordingsDirectory: URL? { get }

    func listRecordings(filter: VoiceMemoListFilter) async throws -> [VoiceMemoRecord]
    func recording(matchingID id: String) async throws -> VoiceMemoRecord
    func embeddedTranscript(for id: String) async throws -> VoiceMemoEmbeddedTranscript?
    func localAudioURL(for id: String) async throws -> URL?
}

public extension VoiceMemosStore {
    var recordingsDirectory: URL? { nil }
}

import Foundation
import GrannyCore

/// Seam abstracting strictly read-only access to Apple Voice Memos via TSRP.
public protocol VoiceMemosStore: Sendable {
    func listRecordings(filter: VoiceMemoListFilter) async throws -> [VoiceMemoRecord]
    func recording(matchingID id: String) async throws -> VoiceMemoRecord
    func embeddedTranscript(for id: String) async throws -> VoiceMemoTranscriptResult?
    func localAudioURL(for id: String) async throws -> URL?
}

/// Read-only Voice Memos browse, search, embedded transcript, and non-mutating export service.
public struct VoiceMemosService: Sendable {
    public let store: any VoiceMemosStore

    public init(store: any VoiceMemosStore) {
        self.store = store
    }

    public func list(filter: VoiceMemoListFilter = .init()) async throws -> [VoiceMemoSummary] {
        _ = filter
        throw GrannyError(
            code: "not_implemented",
            message: "VoiceMemosService.list is not implemented yet.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func search(
        query: String,
        filter: VoiceMemoListFilter = .init()
    ) async throws -> [VoiceMemoSummary] {
        _ = (query, filter)
        throw GrannyError(
            code: "not_implemented",
            message: "VoiceMemosService.search is not implemented yet.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func transcript(for id: String) async throws -> VoiceMemoTranscriptResult {
        _ = id
        throw GrannyError(
            code: "not_implemented",
            message: "VoiceMemosService.transcript is not implemented yet.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func exportAudio(for id: String, to destinationURL: URL) async throws -> VoiceMemoExportResult {
        _ = (id, destinationURL)
        throw GrannyError(
            code: "not_implemented",
            message: "VoiceMemosService.exportAudio is not implemented yet.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}

import Foundation

/// Configuration governing model loading and execution inside a `TranscriptionEngine`.
public struct EngineConfiguration: Sendable, Equatable {
    public let offline: Bool
    public let diarize: Bool

    public init(offline: Bool = false, diarize: Bool = false) {
        self.offline = offline
        self.diarize = diarize
    }
}

/// Seam abstracting FluidAudio model loading, offline enforcement, ASR, and optional diarization.
public protocol TranscriptionEngine: Sendable {
    func prepare(configuration: EngineConfiguration) async throws
    func transcribe(
        stagedPCMURL: URL,
        duration: Double,
        configuration: EngineConfiguration
    ) async throws -> RawTranscriptionOutput
}

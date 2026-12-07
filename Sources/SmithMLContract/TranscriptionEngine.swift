import Foundation
import SmithCore

/// Selectable on-device transcription backend.
public enum TranscriptionEngineKind: String, CaseIterable, Sendable {
    case fluid
    case apple

    public func supports(diarize: Bool) -> Bool {
        self == .fluid || !diarize
    }

    /// Rejects flag combinations the engine cannot serve, before any audio is decoded or model loaded.
    public func validate(configuration: EngineConfiguration) throws {
        guard supports(diarize: configuration.diarize) else {
            throw SmithError(
                code: "apple_diarization_unsupported",
                message: "Apple Speech does not provide speaker labels.",
                exitCode: .usageError,
                remediation: "Use --engine fluid with --diarize, or omit --diarize."
            )
        }
    }
}

/// Configuration governing model loading and execution inside a `TranscriptionEngine`.
public struct EngineConfiguration: Sendable, Equatable {
    public let offline: Bool
    public let diarize: Bool

    public init(offline: Bool = false, diarize: Bool = false) {
        self.offline = offline
        self.diarize = diarize
    }
}

/// An engine that takes the media file as it is and decodes it itself, such as the Model Listener. Its
/// timestamps are already on the file's own timeline.
public protocol FileTranscriptionEngine: TranscriptionEngine {
    func transcribe(fileAt url: URL, configuration: EngineConfiguration) async throws -> RawTranscriptionOutput
}

/// Loads an on-device engine, enforces offline operation, and transcribes audio with optional speaker labels.
public protocol TranscriptionEngine: Sendable {
    func prepare(configuration: EngineConfiguration) async throws
    func transcribe(
        stagedPCMURL: URL,
        duration: Double,
        configuration: EngineConfiguration
    ) async throws -> RawTranscriptionOutput
}

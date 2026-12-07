import Foundation

/// Selectable on-device transcription backend.
public enum TranscriptionEngineKind: String, CaseIterable, Sendable {
    case fluid
    case apple

    public func supports(diarize: Bool) -> Bool {
        self == .fluid || !diarize
    }

    public func validate(configuration: EngineConfiguration) throws {
        if self == .apple {
            try AppleSpeechTranscriptionEngine.validate(configuration: configuration)
        }
    }

    public func makeEngine() -> any TranscriptionEngine {
        switch self {
        case .fluid: FluidAudioTranscriptionEngine()
        case .apple: AppleSpeechTranscriptionEngine()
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

/// Loads an on-device engine, enforces offline operation, and transcribes audio with optional speaker labels.
public protocol TranscriptionEngine: Sendable {
    func prepare(configuration: EngineConfiguration) async throws
    func transcribe(
        stagedPCMURL: URL,
        duration: Double,
        configuration: EngineConfiguration
    ) async throws -> RawTranscriptionOutput
}

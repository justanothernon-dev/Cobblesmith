import Foundation
import SmithCore

public enum SpeechModelID: String, Codable, Sendable, CaseIterable {
    case phonon31m
    case kokoroV3 = "kokoro-v3"
}

public enum SpeechAudioContainerFormat: String, Codable, Sendable, CaseIterable {
    case wav
    case caf

    public static func resolve(_ raw: String) throws -> SpeechAudioContainerFormat {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "wav":
            return .wav
        case "caf", "opus":
            return .caf
        default:
            throw SmithError(
                code: "unsupported_audio_format",
                message: "Unsupported audio format '\(raw)'. Supported formats are wav and caf (Opus).",
                exitCode: .usageError
            )
        }
    }
}

public struct SpeakReceipt: Codable, Sendable, Equatable {
    public let path: String
    public let format: String
    public let model: String
    public let voice: String
    public let durationSeconds: Double
    public let bytes: Int

    public init(
        path: String,
        format: String,
        model: String,
        voice: String,
        durationSeconds: Double,
        bytes: Int
    ) {
        self.path = path
        self.format = format
        self.model = model
        self.voice = voice
        self.durationSeconds = durationSeconds
        self.bytes = bytes
    }
}

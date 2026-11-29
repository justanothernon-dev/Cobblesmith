import Foundation
import GrannyCore

/// Metadata for a temporary 16 kHz mono PCM file decoded from an Apple media container.
public struct StagedAudio: Sendable, Equatable {
    public let url: URL
    public let duration: Double
    public let sampleRate: Int
    public let channels: Int

    public init(url: URL, duration: Double, sampleRate: Int = 16_000, channels: Int = 1) {
        self.url = url
        self.duration = duration
        self.sampleRate = sampleRate
        self.channels = channels
    }
}

/// Decodes supported Apple audio and video containers into temporary 16 kHz mono PCM via `AVAssetReader`.
public enum MediaAudioDecoder {
    public static let supportedExtensions: Set<String> = ["wav", "m4a", "qta", "caf", "mp4", "mov"]

    public static func withStagedPCM<T: Sendable>(
        from inputURL: URL,
        temporaryRoot: URL = FileManager.default.temporaryDirectory,
        operation: (StagedAudio) async throws -> T
    ) async throws -> T {
        _ = (inputURL, temporaryRoot, operation)
        throw GrannyError(
            code: "not_implemented",
            message: "MediaAudioDecoder.withStagedPCM is not implemented yet.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}

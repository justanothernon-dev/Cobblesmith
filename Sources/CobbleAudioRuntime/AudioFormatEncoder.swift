import Foundation
import SmithCore
import SmithMLContract

public struct SynthesizedPCM: Sendable, Equatable {
    public let samples: [Float]
    public let sampleRate: Double

    public init(samples: [Float], sampleRate: Double) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var durationSeconds: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(samples.count) / sampleRate
    }
}

public struct EncodedAudioPayload: Sendable, Equatable {
    public let data: Data
    public let format: SpeechAudioContainerFormat
    public let contentType: String

    public init(data: Data, format: SpeechAudioContainerFormat, contentType: String) {
        self.data = data
        self.format = format
        self.contentType = contentType
    }
}

public enum AudioFormatEncoder {
    public static func encode(_ pcm: SynthesizedPCM, format rawFormat: String) throws -> EncodedAudioPayload {
        _ = (pcm, rawFormat)
        throw SmithError(code: "not_implemented", message: "AudioFormatEncoder.encode pending Slice 3")
    }
}

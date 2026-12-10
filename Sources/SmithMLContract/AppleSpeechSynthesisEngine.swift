import AVFoundation
import Foundation
import SmithCore

/// Speaks text with a macOS system voice through `AVSpeechSynthesizer`, with no model download.
public struct AppleSpeechSynthesisEngine: Sendable {
    /// How long the synthesizer may go without delivering audio before the request fails.
    static let watchdog = Duration.seconds(30)

    public init() {}

    /// Speaks `request.text` into its output file. A protected destination is refused before any audio is made.
    public func speak(_ request: SpeakRequest) async throws -> SpeakReceipt {
        try SpeakOutput.checkDestination(request.outputURL)
        let voice: String? = if let requested = request.voice {
            try Self.resolveVoice(
                requested,
                installed: AVSpeechSynthesisVoice.speechVoices().map { .init(identifier: $0.identifier, name: $0.name) }
            )
        } else {
            nil
        }
        let pcm = try await Self.collect(from: LiveSpeechBufferSource(text: request.text, voiceIdentifier: voice))
        let audio = try AudioFormatEncoder.encode(pcm, format: request.format.rawValue)
        let spokenBy = voice ?? AVSpeechSynthesisVoice(language: nil)?.identifier
        return try SpeakOutput.write(
            audio.data, for: request, voice: spokenBy, durationSeconds: pcm.durationSeconds
        )
    }

    struct Voice: Sendable, Equatable {
        let identifier: String
        let name: String
    }

    /// The identifier of the voice `requested` names, by identifier or case-insensitive display name.
    /// `nil` asks for the system default voice.
    static func resolveVoice(_ requested: String?, installed: [Voice]) throws -> String? {
        guard let requested else { return nil }
        let match = installed.first { $0.identifier == requested }
            ?? installed.first { $0.name.caseInsensitiveCompare(requested) == .orderedSame }
        if let match { return match.identifier }
        throw SmithError(
            code: "voice_not_found",
            message: "macOS has no installed voice named '\(requested)'.",
            exitCode: .usageError,
            hint: "Installed voices: \(Set(installed.map(\.name)).sorted().joined(separator: ", "))"
        )
    }

    /// Gathers one utterance's audio. It resolves once: on the source's end marker, on cancellation, or when
    /// the watchdog sees no audio for `timeout`.
    static func collect(
        from source: any SpeechBufferSource, timeout: Duration = watchdog
    ) async throws -> SynthesizedPCM {
        let (events, continuation) = AsyncStream.makeStream(of: SpeechBufferEvent.self)
        source.start { continuation.yield($0) }
        var samples: [Float] = []
        var sampleRate = 0.0
        var finished = false
        defer { if !finished { source.stop() } }
        var iterator = events.makeAsyncIterator()
        while !finished {
            let watchdog = Task {
                try await Task.sleep(for: timeout)
                continuation.yield(.timedOut)
            }
            let event = await iterator.next()
            watchdog.cancel()
            try Task.checkCancellation()
            switch event {
            case .samples(let chunk, let rate):
                guard sampleRate == 0 || sampleRate == rate else {
                    throw failure("The system voice changed sample rate mid-utterance.")
                }
                sampleRate = rate
                samples += chunk
            case .end:
                finished = true
            case .unreadable:
                throw failure("The system voice returned audio in an unsupported format.")
            case .timedOut, nil:
                throw failure("The system voice stopped responding.")
            }
        }
        guard !samples.isEmpty else { throw failure("The system voice produced no audio.") }
        return SynthesizedPCM(samples: samples, sampleRate: sampleRate)
    }

    /// Copies a synthesizer buffer's samples out as mono Float32, averaging channels. `nil` for a format
    /// other than Float32 or Int16.
    static func monoSamples(from buffer: AVAudioPCMBuffer) -> [Float]? {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        // Interleaved audio keeps every channel in the first pointer, `stride` samples apart.
        let interleaved = buffer.format.isInterleaved
        let stride = buffer.stride
        func mix(_ sample: (_ channel: Int, _ index: Int) -> Float) -> [Float] {
            (0..<frames).map { frame in
                var sum: Float = 0
                for channel in 0..<channels {
                    sum += sample(interleaved ? 0 : channel, frame * stride + (interleaved ? channel : 0))
                }
                return sum / Float(channels)
            }
        }
        if let data = buffer.floatChannelData {
            return mix { data[$0][$1] }
        }
        if let data = buffer.int16ChannelData {
            return mix { Float(data[$0][$1]) / Float(Int16.max) }
        }
        return nil
    }

    private static func failure(_ message: String) -> SmithError {
        SmithError(
            code: "speech_synthesis_failed", message: message, exitCode: .runtimeOrUncertainFailure
        )
    }
}

enum SpeechBufferEvent: Sendable, Equatable {
    case samples([Float], sampleRate: Double)
    case end
    case unreadable
    case timedOut
}

/// One utterance being synthesized. `start` delivers its audio; `stop` abandons it.
protocol SpeechBufferSource: Sendable {
    func start(_ deliver: @escaping @Sendable (SpeechBufferEvent) -> Void)
    func stop()
}

/// The only owner of the non-`Sendable` synthesizer and utterance: both are touched on `queue` alone.
private final class LiveSpeechBufferSource: SpeechBufferSource, @unchecked Sendable {
    private let text: String
    private let voiceIdentifier: String?
    private let queue = DispatchQueue(label: "dev.cobblesmith.apple-speech-synthesis")
    private var synthesizer: AVSpeechSynthesizer?

    init(text: String, voiceIdentifier: String?) {
        self.text = text
        self.voiceIdentifier = voiceIdentifier
    }

    func start(_ deliver: @escaping @Sendable (SpeechBufferEvent) -> Void) {
        queue.async {
            let synthesizer = AVSpeechSynthesizer()
            let utterance = AVSpeechUtterance(string: self.text)
            utterance.voice = self.voiceIdentifier.flatMap(AVSpeechSynthesisVoice.init(identifier:))
                ?? AVSpeechSynthesisVoice(language: nil)
            self.synthesizer = synthesizer
            synthesizer.write(utterance) { buffer in
                // The synthesizer reuses its buffer, so the samples are copied before returning.
                guard let pcm = buffer as? AVAudioPCMBuffer else { return deliver(.unreadable) }
                guard pcm.frameLength > 0 else { return deliver(.end) }
                guard let samples = AppleSpeechSynthesisEngine.monoSamples(from: pcm) else {
                    return deliver(.unreadable)
                }
                deliver(.samples(samples, sampleRate: pcm.format.sampleRate))
            }
        }
    }

    func stop() {
        queue.async {
            _ = self.synthesizer?.stopSpeaking(at: .immediate)
        }
    }
}

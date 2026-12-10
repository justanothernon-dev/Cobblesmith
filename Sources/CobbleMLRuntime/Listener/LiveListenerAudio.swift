import Foundation
import SmithCore
import SmithMLContract

/// The listener's own audio models, used when no handler is injected: the speech synthesis service and one
/// warm Parakeet Ultra engine. Each loads on the first request that needs it and is shared by later ones.
struct LiveListenerAudio: Sendable {
    private let synthesize: @Sendable (SpeechSynthesisRequest) async throws -> SynthesizedSpeech
    private let engine: any TranscriptionEngine
    let loadedModelIDs: @Sendable () async -> [String]
    private let lane: SerialExecutionLane

    init(lane: SerialExecutionLane) {
        let speech = SpeechSynthesisService()
        let engine = FluidAudioTranscriptionEngine()
        self.init(lane: lane, engine: engine, loadedModelIDs: {
            let models = await speech.loadedModelIDs
            return await engine.isLoaded ? models + ["parakeet-ultra"] : models
        }, synthesize: { try await speech.synthesize($0) })
    }

    init(lane: SerialExecutionLane, engine: any TranscriptionEngine,
         loadedModelIDs: @escaping @Sendable () async -> [String],
         synthesize: @escaping @Sendable (SpeechSynthesisRequest) async throws -> SynthesizedSpeech) {
        self.lane = lane
        self.engine = engine
        self.loadedModelIDs = loadedModelIDs
        self.synthesize = synthesize
    }

    func speech(_ input: ListenerSpeakRequest) async throws -> (ListenerSpeakReply, Data) {
        guard input.model != .apple else { throw SpeechSynthesisService.appleModelUnsupported }
        return try await lane.run { [synthesize] in
            let speech = try await synthesize(SpeechSynthesisRequest(
                text: input.text, model: input.model, voice: input.voice,
                offline: input.offline
            ))
            let encoded = try AudioFormatEncoder.encode(speech.pcm, format: input.format.rawValue)
            return (ListenerSpeakReply(format: input.format, model: speech.model, voice: speech.voice,
                                       durationSeconds: speech.pcm.durationSeconds), encoded.data)
        }
    }

    /// Stages the uploaded bytes in an owner-only file for the decoder, transcribes them, and removes the
    /// file whether or not transcription succeeded.
    func transcribe(_ input: ListenerTranscribeRequest, bytes: Data) async throws -> RawTranscriptionOutput {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-listener-audio-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let staged = directory.appendingPathComponent("upload.\(Self.safeExtension(of: input.filenameHint))")
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            guard FileManager.default.createFile(
                atPath: staged.path, contents: bytes, attributes: [.posixPermissions: 0o600]
            ) else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            throw SmithError(
                code: "audio_staging_failed",
                message: "Could not stage the uploaded audio: \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        do {
            return try await lane.run { [engine] in
                try await TranscriptionService(engine: engine).rawTranscript(
                    of: staged, configuration: .init(offline: input.offline)
                )
            }
        } catch let error as SmithError {
            // The staged file is the listener's own; a client is told about its upload, never that path.
            throw SmithError(
                code: error.code,
                message: error.message.replacingOccurrences(of: staged.path, with: "the uploaded audio"),
                exitCode: error.exitCode,
                remediation: error.remediation,
                retrySafe: error.retrySafe
            )
        }
    }

    /// The upload's extension when it is a short plain one, so the staged name never carries client text.
    private static func safeExtension(of filename: String) -> String {
        let candidate = URL(fileURLWithPath: filename).pathExtension.lowercased()
        let plain = !candidate.isEmpty && candidate.count <= 5
            && candidate.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return plain ? candidate : "wav"
    }
}

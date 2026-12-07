import CobbleAudioRuntime
import Foundation
import SmithCore
import SmithMLContract

/// The listener's own audio models, used when no handler is injected: the speech synthesis service and one
/// warm Parakeet Ultra engine. Each loads on the first request that needs it and is shared by later ones.
struct LiveListenerAudio: Sendable {
    private let speechService = SpeechSynthesisService()
    private let engine = FluidAudioTranscriptionEngine()
    private let lane: SerialExecutionLane

    init(lane: SerialExecutionLane = SerialExecutionLane()) {
        self.lane = lane
    }

    func loadedModelIDs() async -> [String] {
        let speech = await speechService.loadedModelIDs
        return await engine.isLoaded ? speech + [ModelListenerEndpoint.transcriptionModelID] : speech
    }

    func speech(_ input: ListenerSpeechInput) async throws -> EncodedAudioPayload {
        let format = try SpeechAudioContainerFormat.resolve(input.responseFormat ?? "wav")
        let configured = (try? SmithConfigLoader.load()).map(SpeechSettings.kokoroFoldedGenerator) ?? false
        let speech = try await lane.run { [speechService] in
            try await speechService.synthesize(SpeechSynthesisRequest(
                text: input.input,
                model: input.model.flatMap(SpeechModelID.init(rawValue:)) ?? .standard,
                voice: input.voice,
                kokoroFolded: input.kokoroFolded || configured
            ))
        }
        return try AudioFormatEncoder.encode(speech.pcm, format: format.rawValue)
    }

    /// Stages the uploaded bytes in an owner-only file for the decoder, transcribes them, and removes the
    /// file whether or not transcription succeeded.
    func transcribe(_ input: ListenerTranscribeInput) async throws -> Data {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-listener-audio-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let staged = directory.appendingPathComponent("upload.\(Self.safeExtension(of: input.filename))")
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            guard FileManager.default.createFile(
                atPath: staged.path, contents: input.audioBytes, attributes: [.posixPermissions: 0o600]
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
        let raw: RawTranscriptionOutput
        do {
            raw = try await lane.run { [engine] in
                try await TranscriptionService(engine: engine).rawTranscript(of: staged)
            }
        } catch let error as SmithError {
            // The staged file is the listener's own; a client is told about its upload, never that path.
            throw SmithError(
                code: error.code,
                message: error.message.replacingOccurrences(of: staged.path, with: "the uploaded audio"),
                exitCode: error.exitCode
            )
        }
        let verbose = input.responseFormat == "verbose_json"
        let reply = ListenerTranscriptionReply(
            text: raw.text,
            language: nil,
            durationSeconds: verbose ? raw.duration : nil,
            segments: verbose ? raw.segments : nil,
            words: verbose ? raw.words : nil
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(reply)
    }

    /// The upload's extension when it is a short plain one, so the staged name never carries client text.
    private static func safeExtension(of filename: String) -> String {
        let candidate = URL(fileURLWithPath: filename).pathExtension.lowercased()
        let plain = !candidate.isEmpty && candidate.count <= 5
            && candidate.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return plain ? candidate : "wav"
    }
}

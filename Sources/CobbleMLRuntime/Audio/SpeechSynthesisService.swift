import FluidAudio
import Foundation
import os
import SmithCore
import SmithMLContract

/// One piece of text to speak and the model and voice to speak it with.
public struct SpeechSynthesisRequest: Sendable, Equatable {
    public let text: String
    public let model: SpeechModelID
    public let voice: String?
    public let temperature: Float?
    public let offline: Bool

    public init(
        text: String,
        model: SpeechModelID = .standard,
        voice: String? = nil,
        temperature: Float? = nil,
        offline: Bool = false
    ) {
        self.text = text
        self.model = model
        self.voice = voice
        self.temperature = temperature
        self.offline = offline
    }
}

/// Synthesized samples and the voice that spoke them.
public struct SynthesizedSpeech: Sendable, Equatable {
    public let pcm: SynthesizedPCM
    public let model: SpeechModelID
    public let voice: String

    public init(pcm: SynthesizedPCM, model: SpeechModelID, voice: String) {
        self.pcm = pcm
        self.model = model
        self.voice = voice
    }
}

/// Speaks text with Phonon 31m. It loads the model on the first request that names it, shares
/// that load between concurrent requests, and keeps the model for the next one. A build without the
/// `MLAudioTTS` trait holds no speech model and answers `capability_not_built`.
public actor SpeechSynthesisService {
    public init() {
        // Keep CLI stderr empty while FluidAudio continues to log through Unified Logging.
        AppLogger.mirrorsToConsole = false
    }

    static var notBuilt: SmithError {
        SmithError(
            code: "capability_not_built",
            message: "This cobble-ml was built without text-to-speech, so it holds no speech model.",
            exitCode: .usageError,
            remediation: "Rebuild cobble-ml with: \(MLRuntimePaths.buildCommand) --traits MLAudioTTS"
        )
    }

    #if MLAudioTTS
    private struct LoadKey: Hashable {
        let model: SpeechModelID
        let offline: Bool
    }

    private var loaded: [SpeechModelID: any SpeechBackend] = [:]
    private var pending: [LoadKey: CoalescedLoad<any SpeechBackend>] = [:]

    /// The speech models in memory, by the ID a request names them with.
    public var loadedModelIDs: [String] { loaded.keys.map(\.rawValue).sorted() }

    /// Downloads, unless `offline`, and loads one model so the first reply starts without a load.
    public func prepare(model: SpeechModelID, offline: Bool) async throws {
        _ = try await backend(for: model, offline: offline)
    }

    public func synthesize(_ request: SpeechSynthesisRequest) async throws -> SynthesizedSpeech {
        guard !request.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SmithError(code: "empty_input", message: "There is no text to speak.", exitCode: .usageError)
        }
        let backend = try await backend(for: request.model, offline: request.offline)
        let voice = request.voice ?? backend.defaultVoice
        do {
            // A voice not yet on disk is fetched during synthesis, which an offline request must not do.
            let pcm = request.offline
                ? try await AudioModelLoader.shared.load(offline: true, modelName: backend.displayName) {
                    try await backend.synthesize(text: request.text, voice: voice, temperature: request.temperature)
                }
                : try await backend.synthesize(text: request.text, voice: voice, temperature: request.temperature)
            return SynthesizedSpeech(pcm: pcm, model: request.model, voice: voice)
        } catch let error as SmithError {
            throw Self.reclassified(error, model: request.model)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SmithError(
                code: "speech_synthesis_failed",
                message: "\(backend.displayName) could not speak the text: \(error.localizedDescription)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
    }

    private func backend(for model: SpeechModelID, offline: Bool) async throws -> any SpeechBackend {
        try Task.checkCancellation()
        if let ready = loaded[model] { return ready }
        let key = LoadKey(model: model, offline: offline)
        let name = Self.displayName(of: model)
        let load = pending[key] ?? {
            let created = CoalescedLoad<any SpeechBackend> {
                try await AudioModelLoader.shared.load(offline: offline, modelName: name) {
                    switch model {
                    case .phonon31m: try await PhononBackend.load()
                    }
                }
            }
            pending[key] = created
            return created
        }()
        do {
            let ready = try await load.value()
            if pending[key] === load { pending[key] = nil }
            loaded[model] = ready
            return ready
        } catch {
            if await load.isFinished, pending[key] === load { pending[key] = nil }
            throw (error as? SmithError).map { Self.reclassified($0, model: model) } ?? error
        }
    }

    private static func displayName(of model: SpeechModelID) -> String {
        switch model {
        case .phonon31m: "Phonon 31m"
        }
    }

    /// An offline cache miss, named the way every other model family reports one.
    private static func reclassified(_ error: SmithError, model: SpeechModelID) -> SmithError {
        guard error.code == "offline_model_unavailable" else { return error }
        return AudioModelWarmer.notCached(displayName(of: model), family: .tts)
    }
    #else
    public var loadedModelIDs: [String] { [] }

    public func prepare(model: SpeechModelID, offline: Bool) async throws {
        throw Self.notBuilt
    }

    public func synthesize(_ request: SpeechSynthesisRequest) async throws -> SynthesizedSpeech {
        throw Self.notBuilt
    }
    #endif
}

#if MLAudioTTS
/// One loaded FluidAudio speech model.
private protocol SpeechBackend: Sendable {
    var displayName: String { get }
    var defaultVoice: String { get }
    func synthesize(text: String, voice: String, temperature: Float?) async throws -> SynthesizedPCM
}

private func voiceNotFound(_ voice: String, model: String, available: [String]) -> SmithError {
    SmithError(
        code: "voice_not_found",
        message: "\(model) has no voice named '\(voice)'.",
        exitCode: .usageError,
        hint: "Available voices: \(available.sorted().joined(separator: ", "))"
    )
}

private struct PhononBackend: SpeechBackend {
    let manager: PocketTtsSmallManager
    let displayName = "Phonon 31m"
    let defaultVoice = SpeechModelID.phonon31m.defaultVoice

    static func load() async throws -> PhononBackend {
        let manager = PocketTtsSmallManager(model: .phonon31m)
        try await manager.initialize()
        return PhononBackend(manager: manager)
    }

    func synthesize(text: String, voice: String, temperature: Float?) async throws -> SynthesizedPCM {
        let voices = try await manager.availableVoices()
        guard voices.contains(voice) else { throw voiceNotFound(voice, model: displayName, available: voices) }
        let samples = try await manager.synthesizeSamples(text: text, voice: voice, temperature: temperature)
        return SynthesizedPCM(samples: samples, sampleRate: Double(PocketTtsConstants.audioSampleRate))
    }
}
#endif

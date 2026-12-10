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
    public let offline: Bool

    public init(
        text: String,
        model: SpeechModelID = .standard,
        voice: String? = nil,
        offline: Bool = false
    ) {
        self.text = text
        self.model = model
        self.voice = voice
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

/// Speaks text with Phonon 31m or Kokoro v3. It loads a model on the first request that names it, shares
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
            remediation: "Use cobble speak --model apple for a built-in macOS voice, or rebuild cobble-ml with: "
                + "\(MLRuntimePaths.buildCommand) --traits MLAudioTTS"
        )
    }

    /// The Apple voice runs inside `cobble`, so `cobble-ml` and the Model Listener refuse it.
    public static var appleModelUnsupported: SmithError {
        SmithError(
            code: "usage_error",
            message: "cobble-ml does not speak with --model apple.",
            exitCode: .usageError,
            remediation: "Run cobble speak --model apple."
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
        guard request.model != .apple else { throw Self.appleModelUnsupported }
        let backend = try await backend(for: request.model, offline: request.offline)
        let voice = request.voice ?? backend.defaultVoice
        do {
            // A voice not yet on disk is fetched during synthesis, which an offline request must not do.
            let pcm = request.offline
                ? try await AudioModelLoader.shared.load(offline: true, modelName: backend.displayName) {
                    try await backend.synthesize(text: request.text, voice: voice)
                }
                : try await backend.synthesize(text: request.text, voice: voice)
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
        guard model != .apple else { throw Self.appleModelUnsupported }
        if let ready = loaded[model] { return ready }
        let key = LoadKey(model: model, offline: offline)
        let name = Self.displayName(of: model)
        let load = pending[key] ?? {
            let created = CoalescedLoad<any SpeechBackend> {
                try await AudioModelLoader.shared.load(offline: offline, modelName: name) {
                    switch model {
                    case .apple: throw SpeechSynthesisService.appleModelUnsupported
                    case .phonon31m: try await PhononBackend.load()
                    case .kokoroV3: try await KokoroBackend.load()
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
        case .apple: "the Apple voice"
        case .phonon31m: "Phonon 31m"
        case .kokoroV3: "Kokoro v3"
        }
    }

    /// An offline cache miss, named the way every other model family reports one.
    private static func reclassified(_ error: SmithError, model: SpeechModelID) -> SmithError {
        guard error.code == "offline_model_unavailable" else { return error }
        // `cobble ml warm --models tts` fetches the standard model; any other is fetched by speaking once.
        guard model != .standard else { return AudioModelWarmer.notCached(displayName(of: model), family: .tts) }
        return SmithError(
            code: "model_not_cached",
            message: "\(displayName(of: model)) is not in the local model cache and downloads are disabled.",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Run cobble speak --model \(model.rawValue) once without --offline first."
        )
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
    func synthesize(text: String, voice: String) async throws -> SynthesizedPCM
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
    let defaultVoice = PocketTtsSmallModel.phonon31m.defaultVoice

    static func load() async throws -> PhononBackend {
        let manager = PocketTtsSmallManager(model: .phonon31m)
        try await manager.initialize()
        return PhononBackend(manager: manager)
    }

    func synthesize(text: String, voice: String) async throws -> SynthesizedPCM {
        let voices = try await manager.availableVoices()
        guard voices.contains(voice) else { throw voiceNotFound(voice, model: displayName, available: voices) }
        let samples = try await manager.synthesizeSamples(text: text, voice: voice)
        return SynthesizedPCM(samples: samples, sampleRate: Double(PocketTtsConstants.audioSampleRate))
    }
}

private struct KokoroBackend: SpeechBackend {
    let manager: KokoroAneManager
    let displayName = "Kokoro v3"
    let defaultVoice = KokoroAneConstants.defaultVoice

    static func load() async throws -> KokoroBackend {
        let manager = KokoroAneManager(version: .v3)
        try await manager.initialize()
        return KokoroBackend(manager: manager)
    }

    func synthesize(text: String, voice: String) async throws -> SynthesizedPCM {
        do {
            let result = try await manager.synthesizeDetailed(text: text, voice: voice)
            return SynthesizedPCM(samples: result.samples, sampleRate: Double(result.sampleRate))
        } catch KokoroAneError.voiceNotFound(let missing, _, let available) {
            throw voiceNotFound(missing, model: displayName, available: available)
        }
    }
}
#endif

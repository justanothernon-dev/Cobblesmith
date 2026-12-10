import FluidAudio
import Foundation
import SmithMLContract

/// What this build of the audio runtime can do and which models it already holds, read without loading any.
public enum AudioRuntimeCapabilities {
    /// Package traits compiled into this build. `MLAudioTTS` forwards to FluidAudio's `TTS` trait.
    public static var traits: [String] {
        var enabled = ["Diarizer"]
        #if MLAudioTTS
        enabled.append("MLAudioTTS")
        #endif
        return enabled
    }

    /// FluidAudio's model cache root for the current user.
    public static var modelCacheDirectory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("FluidAudio/Models", isDirectory: true)
    }

    /// FluidAudio's separate macOS text-to-speech model cache, resolved without creating directories.
    public static var speechModelCacheDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/fluidaudio/Models")
    }

    /// Supported model caches on disk, sorted. Checks file layout without loading models.
    public static func cachedModels(
        in directory: URL? = modelCacheDirectory, speechModelsIn speechDirectory: URL = speechModelCacheDirectory
    ) -> [String] {
        var cached: [String] = []
        let parakeet = Repo.parakeetUltra.folderName
        if let directory,
           AsrModels.modelsExist(at: directory.appendingPathComponent(parakeet), version: .ultra) {
            cached.append(parakeet)
        }
        if hasCurrentNemotronCache(in: directory) {
            cached.append(Repo.nemotron3Diarization.folderName)
        }
        if hasPhononCache(in: speechDirectory) {
            cached.append(SpeechModelID.phonon31m.rawValue)
        }
        if hasKokoroCache(in: speechDirectory) {
            cached.append(SpeechModelID.kokoroV3.rawValue)
        }
        return cached.sorted()
    }

    static func hasCurrentNemotronCache(in directory: URL? = modelCacheDirectory) -> Bool {
        guard let directory else { return false }
        let root = directory.appendingPathComponent(Repo.nemotron3Diarization.folderName)
        let marker = root.appendingPathComponent(ModelNames.Nemotron3.weightsVersionFile)
        let cachedVersion = (try? String(contentsOf: marker, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let config = Nemotron3Config.offline
        let bundle = "\(config.hubSubdirectory)/\(config.modelFileName)"
        return cachedVersion == ModelNames.Nemotron3.weightsVersion
            && isRegularFile(ModelNames.Nemotron3.silenceEmbeddingFile, in: root)
            && hasCompiledBundle(bundle, in: root)
    }

    private static func hasPhononCache(in directory: URL) -> Bool {
        let root = directory.appendingPathComponent("\(Repo.pocketTts.folderName)/phonon/phonon-31m-en")
        let bundles = [ModelNames.PocketTTS.pocketStateFile, ModelNames.PocketTTS.mimiDecoderFile]
        return bundles.allSatisfy { hasCompiledBundle($0, in: root) }
            && ["arch.json", "pocket_state.json", "constants_bin/bos_emb.bin", "constants_bin/input_bias.bin",
                "constants_bin/tokenizer.model", "constants_bin/text_embed_table.bin",
                "constants_bin/default.safetensors"].allSatisfy { isRegularFile($0, in: root) }
    }

    private static func hasKokoroCache(in directory: URL) -> Bool {
        // FluidAudio's pinned KokoroAneV3Assets revision and default English checkpoint.
        let revision = "6c0750dd02ef9d981fb82f147d784a3f171755ee"
        let root = directory.appendingPathComponent("kokoro-82m-coreml/ANE-v3/\(revision)/en")
        let frontend = directory.appendingPathComponent(Repo.kokoro.folderName)
        let stages = [
            "base/KokoroAlbert", "base/KokoroPostAlbert", "base/KokoroNoise_v2", "base/KokoroProsody_v2",
            "base/KokoroTail_v2", "base/KokoroVocoder", "fast/KokoroAlbert_32", "fast/KokoroAlbert_64"
        ]
        let assets = ["manifest.json", "base-index-v3.json", "vocab.json"]
        return ModelNames.G2P.requiredModels.allSatisfy { file in
            file.hasSuffix(".mlmodelc") ? hasCompiledBundle(file, in: frontend) : isRegularFile(file, in: frontend)
        }
            && assets.allSatisfy { isRegularFile($0, in: root) }
            && ["af_heart.bin", "voices/af_heart.bin"].contains { isRegularFile($0, in: root) }
            && stages.allSatisfy { hasKokoroStage($0, in: root) }
    }

    private static func hasKokoroStage(_ stage: String, in directory: URL) -> Bool {
        let source = directory.appendingPathComponent(stage + ".mlpackage")
        let sourceFiles = [
            "Manifest.json", "Data/com.apple.CoreML/model.mlmodel", "Data/com.apple.CoreML/weights/weight.bin"
        ]
        return hasCompiledBundle(stage + ".mlmodelc", in: directory)
            || sourceFiles.allSatisfy { isRegularFile($0, in: source) }
    }

    private static func hasCompiledBundle(_ path: String, in directory: URL) -> Bool {
        let bundle = directory.appendingPathComponent(path)
        return ["coremldata.bin", "model.mil", "weights/weight.bin"].allSatisfy { isRegularFile($0, in: bundle) }
    }

    private static func isRegularFile(_ path: String, in directory: URL) -> Bool {
        let url = directory.appendingPathComponent(path)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else {
            return false
        }
        return values.isRegularFile == true && (values.fileSize ?? 0) > 0
    }
}

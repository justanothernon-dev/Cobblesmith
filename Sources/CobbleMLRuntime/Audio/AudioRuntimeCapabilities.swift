import FluidAudio
import Foundation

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

    /// Names of the model directories already on disk, sorted. Lists the cache only; nothing is downloaded.
    public static func cachedModels(in directory: URL? = modelCacheDirectory) -> [String] {
        guard let directory,
              let entries = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
              ) else {
            return []
        }
        return entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
            .sorted()
    }
}

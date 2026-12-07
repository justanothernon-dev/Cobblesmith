import Foundation
import SmithCore

/// The flat singleton `cobble-ml status` prints, which `cobble` reads before handing work to `cobble-ml`.
public struct MLRuntimeStatus: Codable, Sendable, Equatable {
    public let version: String
    /// The build commit; `cobble` refuses a `cobble-ml` built from a different one.
    public let commit: String
    /// Package traits compiled into this `cobble-ml`, such as `Diarizer` and `MLAudioTTS`.
    public let traits: [String]
    /// Models already on disk: audio models by cache directory name, Core ML models by model ID.
    public let cachedModels: [String]

    public init(
        version: String = SmithCore.version,
        commit: String = SmithCore.buildCommit,
        traits: [String],
        cachedModels: [String]
    ) {
        self.version = version
        self.commit = commit
        self.traits = traits
        self.cachedModels = cachedModels
    }

    /// What `cobble doctor` reports about a `cobble-ml` found at `binaryPath`.
    public func observation(binaryPath: String) -> MLRuntimeObservation {
        MLRuntimeObservation(binaryPath: binaryPath, commit: commit, traits: traits, cachedModels: cachedModels)
    }
}

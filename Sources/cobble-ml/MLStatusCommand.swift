import ArgumentParser
import CobbleAudioRuntime
import SmithCore
import SmithMLContract

/// Prints the flat status singleton `cobble` checks before handing work over. It loads no model.
struct MLStatus: MLCommand {
    static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Report this build's version, commit, traits, and cached models."
    )

    func rendered() async throws -> PermissionHostOneShotResult {
        let status = MLRuntimeStatus(
            traits: AudioRuntimeCapabilities.traits,
            cachedModels: AudioRuntimeCapabilities.cachedModels()
        )
        MLRuntimeLog.logger("status").debug("Reported \(status.cachedModels.count, privacy: .public) cached models")
        return try SmithRenderer.renderSingleton(status)
    }
}

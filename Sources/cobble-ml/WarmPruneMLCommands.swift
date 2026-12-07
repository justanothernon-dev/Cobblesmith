import ArgumentParser
import CobbleAudioRuntime
import CobbleMLModels
import os
import SmithCore
import SmithMLContract

extension ModelCacheManager {
    /// The cache as `cobble-ml` uses it: the pinned manifest, live downloads and Core ML, and FluidAudio's
    /// own cache for the audio families.
    static func live() -> ModelCacheManager {
        ModelCacheManager(
            ttsCompiled: AudioRuntimeCapabilities.traits.contains("MLAudioTTS"),
            externalWarmer: { family, offline in try await AudioModelWarmer.warm(family, offline: offline) }
        )
    }
}

/// Downloads, compiles, and verifies models ahead of time so later runs start without a long first load.
struct WarmML: MLCommand {
    static let configuration = CommandConfiguration(
        commandName: "warm",
        abstract: "Download, compile, and verify models so later runs start fast."
    )

    @OptionGroup var contract: WarmContractOptions

    func rendered() async throws -> PermissionHostOneShotResult {
        let logger = MLRuntimeLog.logger("warm")
        let signposter = MLRuntimeLog.signposter("warm")
        let interval = signposter.beginInterval("warm")
        defer { signposter.endInterval("warm", interval) }
        let receipt = try await ModelCacheManager.live().warm(families: contract.models, offline: contract.offline)
        let families = receipt.warmedFamilies.map(\.rawValue).joined(separator: ",")
        logger.info("Warmed \(families, privacy: .public), offline \(contract.offline, privacy: .public)")
        return try SmithRenderer.renderSingleton(receipt)
    }
}

/// Removes cached model revisions this build no longer uses.
struct PruneML: MLCommand {
    static let configuration = CommandConfiguration(
        commandName: "prune",
        abstract: "Remove cached Core ML model revisions this build no longer uses."
    )

    func rendered() async throws -> PermissionHostOneShotResult {
        let receipt = try ModelCacheManager.live().prune()
        MLRuntimeLog.logger("prune").info(
            "Removed \(receipt.removedDirectories.count, privacy: .public) model revision(s)"
        )
        return try SmithRenderer.renderSingleton(receipt)
    }
}

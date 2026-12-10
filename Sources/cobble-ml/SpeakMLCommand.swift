import ArgumentParser
import CobbleMLRuntime
import Foundation
import os
import SmithCore
import SmithMLContract

/// Speaks text into an audio file with Phonon 31m or Kokoro v3. Needs a build with the `MLAudioTTS` trait.
struct SpeakML: MLCommand {
    static let configuration = CommandConfiguration(
        commandName: "speak",
        abstract: "Speak text into a WAV or Opus CAF file with an on-device voice."
    )

    @OptionGroup var contract: SpeakContractOptions

    func rendered() async throws -> PermissionHostOneShotResult {
        let logger = CobbleMLRuntime.logger("speak")
        let signposter = CobbleMLRuntime.signposter("speak")
        let interval = signposter.beginInterval("speak")
        defer { signposter.endInterval("speak", interval) }

        let cwd = FileManager.default.currentDirectoryPath
        let request = try contract.request { SmithPaths.resolvePath($0, relativeTo: cwd) }
        try SpeakOutput.checkDestination(request.outputURL)
        let folded = try request.kokoroFolded || SpeechSettings.kokoroFoldedGenerator(config: SmithConfigLoader.load())
        let speech = try await SpeechSynthesisService().synthesize(SpeechSynthesisRequest(
            text: request.text, model: request.model, voice: request.voice,
            kokoroFolded: folded, offline: request.offline
        ))
        let audio = try AudioFormatEncoder.encode(speech.pcm, format: request.format.rawValue)
        let receipt = try SpeakOutput.write(
            audio.data, for: request, voice: speech.voice, durationSeconds: speech.pcm.durationSeconds
        )
        logger.info(
            "Spoke \(receipt.durationSeconds, privacy: .public)s with \(receipt.model, privacy: .public)"
        )
        return try SmithRenderer.renderList(SmithPage(results: [receipt]))
    }
}

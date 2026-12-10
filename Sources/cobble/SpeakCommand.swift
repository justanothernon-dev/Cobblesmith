import ArgumentParser
import Foundation
import SmithCore
import SmithMLContract

/// `cobble speak`: speaks text into an audio file with an on-device voice. `--model apple` uses a macOS system
/// voice in this process. The other models run in the Model Listener or a one-shot `cobble-ml`, reached through
/// `MLBridge`, never in `cobble` or the Permission Host.
struct Speak: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "speak",
        abstract: "Speak text into a WAV or Opus CAF file with an on-device voice.",
        discussion: #"Example: cobble speak --out reply.wav "Your order is ready.""#
    )

    @OptionGroup var contract: SpeakContractOptions
    @OptionGroup var options: CobbleOptions

    var route: CommandRoute {
        .local { _, _ in
            let cwd = FileManager.default.currentDirectoryPath
            let resolve: (String) -> String = { SmithPaths.resolvePath($0, relativeTo: cwd) }
            let request = try contract.request(resolvePath: resolve)
            if request.model == .apple {
                let receipt = try await AppleSpeechSynthesisEngine().speak(request)
                return try SmithRenderer.renderList(SmithPage(results: [receipt]))
            }
            return try await MLBridge.speak(
                request, subprocessArguments: contract.forwardedArguments(resolvePath: resolve)
            )
        }
    }
}

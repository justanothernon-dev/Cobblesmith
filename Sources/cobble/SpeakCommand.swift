import ArgumentParser
import Foundation
import SmithCore
import SmithMLContract

/// `cobble speak`: speaks text into an audio file with an on-device voice. The model runs in the Model
/// Listener or a one-shot `cobble-ml`, reached through `MLBridge`, never in `cobble` or the Permission Host.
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
            return try await MLBridge.speak(
                try contract.request(resolvePath: resolve),
                subprocessArguments: contract.forwardedArguments(resolvePath: resolve)
            )
        }
    }
}

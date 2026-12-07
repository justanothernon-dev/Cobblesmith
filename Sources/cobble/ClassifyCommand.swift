import ArgumentParser
import Foundation
import SmithCore
import SmithMLContract

/// `cobble classify`: answers one question about text or an image with Decision 3.0 mini. The model runs in
/// `cobble-ml` through `MLBridge`, never in `cobble` or the Permission Host.
struct Classify: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "classify",
        abstract: "Classify text or an image on-device and print every option's probability.",
        discussion: #"Example: cobble classify --schema choice --options '["receipt","invoice","note"]' --text "...""#
    )

    @OptionGroup var contract: ClassifyContractOptions
    @OptionGroup var options: CobbleOptions

    var route: CommandRoute {
        .local { _, _ in
            let cwd = FileManager.default.currentDirectoryPath
            let arguments = contract.forwardedArguments { SmithPaths.resolvePath($0, relativeTo: cwd) }
            return try await MLBridge.verified().forward(["classify"] + arguments)
        }
    }
}

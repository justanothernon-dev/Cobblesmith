import ArgumentParser
import Foundation
import SmithCore
import SmithMLContract

/// `cobble classify`: answers questions about text or images with Decision 3.0 mini. The model runs in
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
            try await MLBridge.classify(contract)
        }
    }
}

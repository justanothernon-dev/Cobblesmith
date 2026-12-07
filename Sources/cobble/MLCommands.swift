import ArgumentParser
import Foundation
import SmithCore
import SmithMLContract

/// `cobble ml`: looks after the models of the optional `cobble-ml` runtime. Every subcommand runs in
/// `cobble-ml` through `MLBridge`, so no model code links into `cobble`.
struct MLCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "ml",
        abstract: "Prepare and tidy the models of the optional local ML runtime.",
        subcommands: [Warm.self, Prune.self]
    )

    struct Warm: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "warm",
            abstract: "Download, compile, and verify local models so later runs start fast."
        )

        @OptionGroup var contract: WarmContractOptions
        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .local { _, _ in try await MLBridge.verified().forward(["warm"] + contract.forwardedArguments) }
        }
    }

    struct Prune: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "prune",
            abstract: "Remove cached model revisions the installed runtime no longer uses."
        )

        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .local { _, _ in try await MLBridge.verified().forward(["prune"]) }
        }
    }
}

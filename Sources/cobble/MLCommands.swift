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
        subcommands: [Status.self, Warm.self, Prune.self, MLListenerCLI.self]
    )

    struct Status: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "status",
            abstract: "Report version, build commit, compiled traits, and cached models of cobble-ml."
        )

        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .local { _, _ in try await MLBridge.verified().forward(["status"]) }
        }
    }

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

/// `cobble ml listener`: the only writer of the Model Listener's launchd job file.
struct MLListenerCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "listener",
        abstract: "Install, remove, or check the on-demand Model Listener on 127.0.0.1:30000.",
        subcommands: [Install.self, Uninstall.self, Status.self]
    )

    struct Install: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "install",
            abstract: "Install the Model Listener so macOS starts it when a local client connects."
        )

        @Flag(help: "Write the launchd job file without loading it.")
        var plistOnly = false

        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .local { _, _ in try renderSingleton(try await MLBridge.listenerAgent().install(plistOnly: plistOnly)) }
        }
    }

    struct Uninstall: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "uninstall",
            abstract: "Stop the Model Listener and remove its launchd job."
        )

        @Flag(help: "Remove the launchd job file without unloading it.")
        var plistOnly = false

        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .local { _, _ in
                try renderSingleton(try await MLBridge.listenerAgent().uninstall(plistOnly: plistOnly))
            }
        }
    }

    struct Status: CobbleCommand {
        static let configuration = CommandConfiguration(
            commandName: "status",
            abstract: "Report whether the Model Listener is installed, loaded, and running, without waking it."
        )

        @OptionGroup var options: CobbleOptions

        var route: CommandRoute {
            .local { _, _ in try renderSingleton(await MLBridge.listenerAgent().status()) }
        }
    }
}

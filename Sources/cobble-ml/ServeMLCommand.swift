import ArgumentParser
import CobbleMLRuntime
import SmithCore
import SmithMLContract

struct ServeML: MLCommand {
    static let configuration = CommandConfiguration(
        commandName: "serve", abstract: "Serve the on-demand Mach Model Listener until idle."
    )

    @Option(help: "Exit after this long without a request, such as 30s or 15m. Defaults to ml.listenerIdleTimeout.")
    var idleTimeout: String?

    func rendered() async throws -> PermissionHostOneShotResult {
        let timeout = try ModelListenerXPC.idleTimeout(flag: idleTimeout, config: SmithConfigLoader.load())
        try await ModelListenerXPCServer.live(idleTimeout: timeout).run()
        return PermissionHostOneShotResult(exitCode: SmithExitCode.success.rawValue)
    }
}

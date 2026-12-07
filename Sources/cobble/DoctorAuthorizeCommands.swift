import ArgumentParser
import CobbleCalendar
import CobbleSemanticIndex
import Foundation
import SmithCore
import SmithIdentity
import SmithMLContract

struct Doctor: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Inspect signing, privacy grants, and installed resources without prompting."
    )
    static let defaultView: OutputView = .summary

    @OptionGroup var options: CobbleOptions
    @OptionGroup var viewOptions: CobbleViewOptions

    var route: CommandRoute {
        var route = CommandRoute.host(rendered)
        route.callerHandoff = { call in
            let reply = try await call.send(call.arguments, .concurrent)
            guard reply.exitCode == SmithExitCode.success.rawValue,
                  var object = try? JSONDecoder().decode([String: JSONValue].self, from: reply.stdout),
                  object["ml"] != nil else {
                return reply
            }
            let mlReport = await Self.inspectCallerMLReport()
            if let mlData = try? JSONEncoder().encode(mlReport),
               let mlJSON = try? JSONDecoder().decode(JSONValue.self, from: mlData) {
                object["ml"] = mlJSON
            }
            return try SmithRenderer.renderSingleton(object)
        }
        return route
    }

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        let view = viewOptions.view ?? Self.defaultView
        // Keep cobble-ml outside Cobblesmith.app's process tree: the Permission Host leaves ML observation to
        // the caller's handoff, while --direct evaluates everything in the caller process.
        if executionMode == .permissionHost {
            let report = try DoctorService(environment: environment, registry: .shared).evaluate(
                executionMode: executionMode,
                view: view,
                mlRuntime: .absent
            )
            return try renderSingleton(report)
        }
        let mlRuntime = await MLBridge.observe()
        let mlListener = await MLBridge.listenerAgent().doctorListener()
        let semanticIndex = (try? SemanticIndexDatabase.inspectStatus()).map {
            DoctorMLReport.SemanticIndex(present: $0.present, syncedAt: $0.syncedAt, vectorSpaceId: $0.vectorSpaceId)
        }
        let report = try DoctorService(environment: environment, registry: .shared).evaluate(
            executionMode: executionMode,
            view: view,
            mlRuntime: mlRuntime,
            mlListener: mlListener,
            mlSemanticIndex: semanticIndex
        )
        return try renderSingleton(report)
    }

    private static func inspectCallerMLReport() async -> DoctorMLReport {
        let mlRuntime = await MLBridge.observe()
        let mlListener = await MLBridge.listenerAgent().doctorListener()
        let semanticIndex = (try? SemanticIndexDatabase.inspectStatus()).map {
            DoctorMLReport.SemanticIndex(present: $0.present, syncedAt: $0.syncedAt, vectorSpaceId: $0.vectorSpaceId)
        }
        return DoctorMLReport.inspect(observation: mlRuntime, listener: mlListener, semanticIndex: semanticIndex)
    }
}

struct Authorize: CobbleCommand {
    static let configuration = CommandConfiguration(
        commandName: "authorize",
        abstract: "Request Contacts, Calendars, Reminders, Photos, and Accessibility access interactively."
    )

    @OptionGroup var options: CobbleOptions
    var route: CommandRoute { .host(rendered) }

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        let service = AuthorizeService(environment: environment)
        try service.requireInteractiveTTY()
        if executionMode == .permissionHost {
            await LiveSystemEnvironment.activatePermissionHost()
        }
        let report: AuthorizeReport
        do {
            defer {
                // Fresh grants change what the warm contact cache and EventKit store can see.
                host?.contactResolver.invalidate()
                CalendarCLI.warmStore(host)?.invalidate()
            }
            report = try service.authorize(executionMode: executionMode)
        }
        return try renderSingleton(report)
    }
}

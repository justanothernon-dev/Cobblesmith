import ArgumentParser
import CobbleCalendar
import CobbleSemanticIndex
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
    var route: CommandRoute { .host(rendered) }

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) async throws -> PermissionHostOneShotResult {
        let view = viewOptions.view ?? Self.defaultView
        // Asks an installed cobble-ml for its status and launchd for the listener's job; no model loads,
        // and a dormant listener stays asleep.
        let mlRuntime = await MLBridge.observe()
        let mlListener = await MLBridge.listenerAgent().doctorListener()
        // The Semantic Index is read through a read-only snapshot; an unreadable file reports presence only.
        let semanticIndex = (try? SemanticIndexDatabase.inspectStatus()).map {
            DoctorMLReport.SemanticIndex(present: $0.present, syncedAt: $0.syncedAt, vectorSpaceId: $0.vectorSpaceId)
        }
        let report = try DoctorService(
            environment: environment,
            registry: .shared
        ).evaluate(
            executionMode: executionMode, view: view, mlRuntime: mlRuntime, mlListener: mlListener,
            mlSemanticIndex: semanticIndex
        )
        return try renderSingleton(report)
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

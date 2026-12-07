import ArgumentParser
import CobbleCalendar
import SmithCore
import SmithIdentity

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
        // Asks an installed cobble-ml for its status only; no model loads and no listener wakes.
        let mlRuntime = await MLBridge.observe()
        let report = try DoctorService(
            environment: environment,
            registry: .shared
        ).evaluate(executionMode: executionMode, view: view, mlRuntime: mlRuntime)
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

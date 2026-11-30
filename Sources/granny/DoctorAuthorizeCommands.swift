import ArgumentParser
import GrannyCore

struct Doctor: WarmHostCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Inspect signing, privacy grants, and installed resources without prompting."
    )

    @OptionGroup var options: GrannyOptions

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment,
        host: WarmHostInvocation?
    ) throws -> PermissionHostOneShotResult {
        let report = try DoctorService(environment: environment).evaluate(executionMode: executionMode)
        return try response(
            [report],
            contactsAccess: report.permissions.contacts,
            preservingFalseFor: ["healthy", "phoneNumberMetadataReady"]
        )
    }
}

struct Authorize: WarmHostCommand {
    static let configuration = CommandConfiguration(
        commandName: "authorize",
        abstract: "Request Contacts, Calendars, and Accessibility access interactively and list other setup steps."
    )

    @OptionGroup var options: GrannyOptions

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
                host?.services.contactResolver.invalidate()
                host?.services.calendarStore.invalidate()
            }
            report = try service.authorize(executionMode: executionMode)
        }
        return try response(
            [report],
            contactsAccess: report.after.contacts,
            preservingFalseFor: ["contactsPrompted", "calendarsPrompted", "accessibilityPrompted"]
        )
    }
}

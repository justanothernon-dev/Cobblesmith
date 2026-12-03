import ArgumentParser
import GrannyCore
import GrannyMessages
import GrannyReminders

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
        let report = try DoctorService(
            environment: environment,
            remindersHealthProvider: { RemindersRuntimeBridge.probeHealth() },
            orphanedMessagesProvider: { LiveWriteHostRuntime().detectOrphanedSecondaryPIDs() }
        ).evaluate(executionMode: executionMode)
        return try response(
            [report],
            contactsAccess: report.permissions.contacts,
            preservingFalseFor: [
                "healthy", "phoneNumberMetadataReady", "frameworkLoaded",
                "remStoreInstantiated", "saveCalled", "available"
            ]
        )
    }
}

struct Authorize: WarmHostCommand {
    static let configuration = CommandConfiguration(
        commandName: "authorize",
        abstract: "Request Contacts, Calendars, Reminders, Photos, and Accessibility access interactively."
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
            preservingFalseFor: [
                "contactsPrompted", "calendarsPrompted", "remindersPrompted", "photosPrompted", "accessibilityPrompted"
            ]
        )
    }
}

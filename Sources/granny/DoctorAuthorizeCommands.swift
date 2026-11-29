import ArgumentParser
import GrannyCore

struct Doctor: GrannyCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Inspect signing, privacy grants, and installed resources without prompting."
    )

    @OptionGroup var options: GrannyOptions

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) throws -> PermissionHostOneShotResult {
        let report = try DoctorService(environment: environment).evaluate(executionMode: executionMode)
        return try response(
            [report],
            contactsAccess: report.permissions.contacts,
            preservingFalseFor: ["healthy", "phoneNumberMetadataReady"]
        )
    }
}

struct Authorize: GrannyCommand {
    static let configuration = CommandConfiguration(
        commandName: "authorize",
        abstract: "Request Contacts, Calendars, and Accessibility access interactively and list other setup steps."
    )

    @OptionGroup var options: GrannyOptions

    func rendered(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) throws -> PermissionHostOneShotResult {
        let report = try AuthorizeService(environment: environment).authorize(executionMode: executionMode)
        return try response(
            [report],
            contactsAccess: report.after.contacts,
            preservingFalseFor: ["contactsPrompted", "calendarsPrompted", "accessibilityPrompted"]
        )
    }
}

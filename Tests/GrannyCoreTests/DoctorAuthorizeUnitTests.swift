import GrannyCore
import Testing

@Suite("DoctorAuthorize Unit Tests")
struct DoctorAuthorizeUnitTests {
    @Test("Authorize leaves a previous Contacts decision alone and lists each outstanding manual grant")
    func authorizeReportsManualGrantsWithoutReprompting() throws {
        let permissions = PermissionSummary(
            contacts: .denied,
            fullDiskAccess: .denied,
            accessibility: .granted,
            automation: .onDemand
        )
        let environment = FixtureSystemEnvironment(
            snapshot: SystemSnapshot(
                bundleIdentifier: nil,
                appBundlePath: nil,
                executionMode: .direct,
                signatureKind: .adhoc,
                signingIdentity: nil,
                entitlements: [],
                permissions: permissions,
                phoneNumberMetadataReady: true,
                bundledSkills: []
            ),
            isInteractiveTTY: true
        )

        let report = try AuthorizeService(environment: environment).authorize(executionMode: .direct)

        #expect(report.before == permissions)
        #expect(report.after == permissions)
        #expect(!report.contactsPrompted)
        #expect(environment.requestContactsCallCount == 0)
        #expect(report.manualSteps.count == 2)
        #expect(report.manualSteps.contains { $0.contains("Full Disk Access") })
        #expect(report.manualSteps.contains { $0.contains("Automation") })
    }
}

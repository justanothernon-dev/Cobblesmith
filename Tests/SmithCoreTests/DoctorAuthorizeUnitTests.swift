import SmithTestSupport
import SmithCore
import Testing

@Suite("DoctorAuthorize Unit Tests")
struct DoctorAuthorizeUnitTests {
    private func snapshot(_ permissions: PermissionSummary) -> SystemSnapshot {
        SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: [],
            permissions: permissions,
            phoneNumberMetadataReady: true,
            bundledSkills: []
        )
    }

    private func permissions(
        accessibility: TCCGrantState = .granted,
        automation: TCCGrantState
    ) -> PermissionSummary {
        PermissionSummary(
            contacts: .granted,
            fullDiskAccess: .granted,
            accessibility: accessibility,
            automation: automation
        )
    }

    @Test("Doctor treats Messages Automation that was never requested as healthy")
    func doctorTreatsUndeterminedAutomationAsHealthy() throws {
        let environment = FixtureSystemEnvironment(snapshot: snapshot(permissions(automation: .notDetermined)))

        let report = try DoctorService(environment: environment).evaluate(executionMode: .permissionHost)

        #expect(report.healthy)
        #expect(report.remediations.isEmpty)
        #expect(report.permissions.automation == .notDetermined)
    }

    @Test("Doctor still flags denied or restricted Messages Automation", arguments: [TCCGrantState.denied, .restricted])
    func doctorFlagsBlockedAutomation(automation: TCCGrantState) throws {
        let environment = FixtureSystemEnvironment(snapshot: snapshot(permissions(automation: automation)))

        let report = try DoctorService(environment: environment).evaluate(executionMode: .permissionHost)

        #expect(!report.healthy)
        #expect(report.remediations.count == 1)
        #expect(report.remediations.contains { $0.contains("Automation") })
    }

    @Test("Authorize prompts once for Accessibility when it is not granted and reports the new state")
    func authorizePromptsForMissingAccessibility() async throws {
        let environment = FixtureSystemEnvironment(
            snapshot: snapshot(permissions(accessibility: .denied, automation: .onDemand)),
            isInteractiveTTY: true,
            accessibilityAfterPrompt: .granted
        )

        let report = try await AuthorizeService(environment: environment).authorize(executionMode: .permissionHost)

        #expect(environment.requestAccessibilityCallCount == 1)
        #expect(report.prompted == ["accessibility"])
        #expect(report.newlyGranted == ["accessibility"])
        #expect(report.permissions.accessibility == .granted)
        #expect(!report.manualSteps.contains { $0.contains("Accessibility") })
    }

    @Test("Authorize leaves a previous Contacts decision alone and lists each outstanding manual grant")
    func authorizeReportsManualGrantsWithoutReprompting() async throws {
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

        let report = try await AuthorizeService(environment: environment).authorize(executionMode: .direct)

        #expect(report.permissions == permissions)
        #expect(report.newlyGranted.isEmpty)
        #expect(report.prompted.isEmpty)
        #expect(report.isOk == false)
        #expect(environment.requestContactsCallCount == 0)
        #expect(environment.requestAccessibilityCallCount == 0)
        #expect(report.manualSteps.count == 2)
        #expect(report.manualSteps.contains { $0.contains("Full Disk Access") })
        #expect(report.manualSteps.contains { $0.contains("Automation") })
    }
}

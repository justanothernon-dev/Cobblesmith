import SmithTestSupport
import CobbleReminders
import Foundation
import SmithCore
import SmithIdentity
import Testing

@Suite("Reminders Permissions Acceptance")
struct RemindersPermissionsAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Packaging Info.plist carries Reminders usage keys alongside calendars entitlement")
    func packagingCarriesRemindersUsageDescriptions() throws {
        let infoURL = repoRoot.appendingPathComponent("Packaging/Info.plist")
        let entURL = repoRoot.appendingPathComponent("Packaging/Cobblesmith.entitlements")
        let infoPlist = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: infoURL), options: [], format: nil
        ) as? [String: Any]
        let entPlist = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: entURL), options: [], format: nil
        ) as? [String: Any]

        #expect((infoPlist?["NSRemindersFullAccessUsageDescription"] as? String)?.isEmpty == false)
        #expect((infoPlist?["NSRemindersUsageDescription"] as? String)?.isEmpty == false)
        #expect(entPlist?["com.apple.security.personal-information.calendars"] as? Bool == true)
    }

    @Test("Doctor passively reports Reminders access and runtime probe health without prompting")
    func doctorPassivelyReportsRemindersAndRuntimeHealth() throws {
        for status in [RemindersAccessStatus.notDetermined, .writeOnly, .denied, .restricted] {
            let env = FixtureSystemEnvironment(snapshot: Self.makeSnapshot(reminders: status), isInteractiveTTY: true)
            let health = RemindersRuntimeHealth(
                frameworkLoaded: true,
                frameworkPath: "/System/Library/PrivateFrameworks/ReminderKit.framework/ReminderKit",
                capabilities: ["sections", "subtasks", "hashtags"],
                missingOptional: ["urgent_alarms"]
            )
            let registry = DomainRegistry(descriptors: [
                CobbleRemindersDomain.makeDescriptor(healthProvider: { health })
            ])
            let report = try DoctorService(
                environment: env, registry: registry
            ).evaluate(executionMode: .permissionHost)

            #expect(env.requestRemindersCallCount == 0)
            #expect(report.healthy == false)
            #expect(report.permissions.reminders == status)
            #expect(report.remindersRuntimeHealth?.frameworkLoaded == true)
            let encoded = try JSONEncoder().encode(report)
            let root = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            let runtime = try #require(root["remindersRuntimeHealth"] as? [String: Any])
            #expect(runtime["remStoreInstantiated"] == nil && runtime["saveCalled"] == nil)
            #expect(report.remediations.contains { $0.localizedCaseInsensitiveContains("reminders") })
        }

        let grantedEnv = FixtureSystemEnvironment(snapshot: Self.makeSnapshot(reminders: .granted))
        let optionalMissing = RemindersRuntimeHealth(
            frameworkLoaded: true, capabilities: ["sections"], missingOptional: ["urgent_alarms"]
        )
        let healthyRegistry = DomainRegistry(descriptors: [
            CobbleRemindersDomain.makeDescriptor(healthProvider: { optionalMissing })
        ])
        let healthyReport = try DoctorService(
            environment: grantedEnv, registry: healthyRegistry
        ).evaluate(executionMode: .permissionHost)
        #expect(healthyReport.healthy == true)

        let brokenRuntime = RemindersRuntimeHealth(frameworkLoaded: false, missingRequired: ["REMStore"])
        let brokenRegistry = DomainRegistry(descriptors: [
            CobbleRemindersDomain.makeDescriptor(healthProvider: { brokenRuntime })
        ])
        let brokenReport = try DoctorService(
            environment: grantedEnv, registry: brokenRegistry
        ).evaluate(executionMode: .permissionHost)
        #expect(brokenReport.healthy == false && !brokenReport.remediations.isEmpty)
    }

    @Test("Authorize prompts for Reminders when not_determined and emits flat singleton JSON")
    func authorizePromptsForRemindersAndEmitsFlatSingleton() async throws {
        let registry = DomainRegistry(descriptors: [CobbleRemindersDomain.descriptor])
        let promptEnv = FixtureSystemEnvironment(
            snapshot: Self.makeSnapshot(reminders: .notDetermined),
            isInteractiveTTY: true,
            afterPromptValues: ["reminders": RemindersAccessStatus.granted.rawValue]
        )
        let prompted = try await AuthorizeService(
            environment: promptEnv, registry: registry
        ).authorize(executionMode: .permissionHost)
        #expect(promptEnv.requestRemindersCallCount == 1)
        #expect(prompted.prompted.contains("reminders"))
        #expect(prompted.newlyGranted.contains("reminders") && prompted.permissions.reminders == .granted)

        let deniedEnv = FixtureSystemEnvironment(
            snapshot: Self.makeSnapshot(reminders: .denied), isInteractiveTTY: true
        )
        let notPrompted = try await AuthorizeService(
            environment: deniedEnv, registry: registry
        ).authorize(executionMode: .permissionHost)
        #expect(deniedEnv.requestRemindersCallCount == 0)
        #expect(!notPrompted.prompted.contains("reminders"))
        #expect(notPrompted.isOk == false)
        #expect(notPrompted.manualSteps.contains { $0.localizedCaseInsensitiveContains("reminders") })

        let json = try #require(String(data: try SmithRenderer.renderSingleton(notPrompted).stdout, encoding: .utf8))
        #expect(json.contains("\"ok\":false"))
        #expect(json.contains("\"reminders\":\"denied\""))
        #expect(!json.contains("remindersPrompted"))
    }

    private static func makeSnapshot(reminders: RemindersAccessStatus) -> SystemSnapshot {
        SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: ["com.apple.security.personal-information.calendars"],
            permissions: PermissionSummary(
                contacts: .granted, calendars: .granted,
                fullDiskAccess: .granted, accessibility: .granted, automation: .onDemand,
                extra: ["reminders": reminders.rawValue]
            ),
            phoneNumberMetadataReady: true,
            bundledSkills: ["reminders"]
        )
    }
}

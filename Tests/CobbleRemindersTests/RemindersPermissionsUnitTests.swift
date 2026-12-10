import SmithTestSupport
import CobbleReminders
import Foundation
import SmithCore
import SmithIdentity
import Testing

struct RemindersPermissionsUnitTests {
    private let registry = DomainRegistry(descriptors: [CobbleRemindersDomain.descriptor])

    private func environment(_ status: RemindersAccessStatus, interactive: Bool = false) -> FixtureSystemEnvironment {
        FixtureSystemEnvironment(snapshot: SystemSnapshot(
            bundleIdentifier: nil, appBundlePath: nil, executionMode: .direct, signatureKind: .localCertificate,
            signingIdentity: nil, entitlements: [], permissions: PermissionSummary(
                contacts: .granted, fullDiskAccess: .granted,
                accessibility: .granted, automation: .granted,
                extra: ["reminders": status.rawValue]
            ), phoneNumberMetadataReady: true, bundledSkills: []
        ), isInteractiveTTY: interactive, afterPromptValues: ["reminders": RemindersAccessStatus.denied.rawValue])
    }

    @Test func directDoctorGivesOneActionForEachAccessState() throws {
        for status in [RemindersAccessStatus.notDetermined, .writeOnly, .denied, .restricted] {
            let report = try DoctorService(
                environment: environment(status), registry: registry
            ).evaluate(executionMode: .direct)
            let expected = status == .notDetermined ? "cobble authorize --direct" : "Privacy & Security > Reminders"
            #expect(report.remediations.count == 1)
            #expect(report.remediations.first?.contains(expected) == true)
        }
    }

    @Test func redirectedAuthorizeLeavesRemindersUndetermined() async {
        let fixture = environment(.notDetermined)
        await #expect(throws: SmithError.self) {
            try await AuthorizeService(environment: fixture, registry: registry).authorize(executionMode: .direct)
        }
        #expect(fixture.requestRemindersCallCount == 0)
    }

    @Test func deniedPromptReportsOneManualStep() async throws {
        let fixture = environment(.notDetermined, interactive: true)
        let report = try await AuthorizeService(environment: fixture, registry: registry)
            .authorize(executionMode: .direct)
        #expect(report.prompted.contains("reminders"))
        #expect(report.permissions.reminders == .denied)
        #expect(report.manualSteps.count == 1)
        #expect(report.manualSteps.first?.contains("Privacy & Security > Reminders") == true)
    }

    @Test func unknownRemindersConfigKeyFailsClosedWithInvalidConfig() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cobble-unknown-rem-key-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"reminders":{"excludeList":["Archive"]}}"#.utf8).write(to: url)
        #expect {
            _ = try SmithConfigLoader.load(from: url, registry: registry)
        } throws: { ($0 as? SmithError)?.code == "invalid_config" }
    }
}

extension RemindersPermissionsUnitTests {
    @Test(arguments: [RemindersAccessStatus.notDetermined, .writeOnly, .restricted, .denied])
    func writesAndDeletedRequireFullRemindersAccess(access: RemindersAccessStatus) async {
        let store = FakeRemindersStore()
        await reminderError("reminders_permission_required", .permissionOrGuardBlocked) {
            _ = try await writeService(store, access: access).create(.init(title: "Permission check"))
        }
        #expect(store.mutations.isEmpty && store.operations.isEmpty)
        let reads = RemindersReadService(permissions: { (.granted, access) }, deleted: {
            Issue.record("Permission denial must precede the Recently Deleted closure")
            return []
        })
        await reminderError("reminders_permission_required", .permissionOrGuardBlocked) { _ = try reads.deleted() }
    }
}

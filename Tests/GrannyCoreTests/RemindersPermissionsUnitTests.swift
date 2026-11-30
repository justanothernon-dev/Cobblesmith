import Foundation
import GrannyCore
import Testing

struct RemindersPermissionsUnitTests {
    private func environment(_ status: RemindersAccessStatus, interactive: Bool = false) -> FixtureSystemEnvironment {
        FixtureSystemEnvironment(snapshot: SystemSnapshot(
            bundleIdentifier: nil, appBundlePath: nil, executionMode: .direct, signatureKind: .localCertificate,
            signingIdentity: nil, entitlements: [], permissions: PermissionSummary(
                contacts: .granted, reminders: status, fullDiskAccess: .granted,
                accessibility: .granted, automation: .granted
            ), phoneNumberMetadataReady: true, bundledSkills: []
        ), isInteractiveTTY: interactive, remindersAfterPrompt: .denied)
    }

    @Test func directDoctorGivesOneActionForEachAccessState() throws {
        for status in [RemindersAccessStatus.notDetermined, .writeOnly, .denied, .restricted] {
            let report = try DoctorService(environment: environment(status)).evaluate(executionMode: .direct)
            let expected = status == .notDetermined ? "granny authorize --direct" : "Privacy & Security > Reminders"
            #expect(report.remediations.count == 1)
            #expect(report.remediations.first?.contains(expected) == true)
        }
    }

    @Test func redirectedAuthorizeLeavesRemindersUndetermined() {
        let fixture = environment(.notDetermined)
        #expect(throws: GrannyError.self) {
            try AuthorizeService(environment: fixture).authorize(executionMode: .direct)
        }
        #expect(fixture.requestRemindersCallCount == 0)
    }

    @Test func deniedPromptReportsOneManualStep() throws {
        let fixture = environment(.notDetermined, interactive: true)
        let report = try AuthorizeService(environment: fixture).authorize(executionMode: .direct)
        #expect(report.remindersPrompted)
        #expect(report.after.reminders == .denied)
        #expect(report.manualSteps.count == 1)
        #expect(report.manualSteps.first?.contains("Privacy & Security > Reminders") == true)
    }

    @Test func unknownRemindersConfigKeyFailsClosedWithInvalidConfig() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("granny-unknown-rem-key-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"reminders":{"excludeList":["Archive"]}}"#.utf8).write(to: url)
        #expect {
            _ = try GrannyConfigLoader.load(from: url)
        } throws: { ($0 as? GrannyError)?.code == "invalid_config" }
    }
}

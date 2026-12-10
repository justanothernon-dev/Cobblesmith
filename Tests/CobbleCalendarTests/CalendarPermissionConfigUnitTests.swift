import SmithTestSupport
import CobbleCalendar
import Foundation
import SmithCore
import SmithIdentity
import Testing

@Suite("Calendar permission and configuration")
struct CalendarPermissionConfigUnitTests {
    @Test("Calendar remediation is retained when the request is denied or full access must be enabled manually")
    func calendarRemediation() async throws {
        let registry = DomainRegistry(descriptors: [CobbleCalendarDomain.descriptor])
        for status in [CalendarsAccessStatus.notDetermined, .writeOnly, .denied, .restricted] {
            let environment = FixtureSystemEnvironment(
                snapshot: SystemSnapshot(
                    bundleIdentifier: nil, appBundlePath: nil, executionMode: .direct,
                    signatureKind: .localCertificate, signingIdentity: nil, entitlements: [],
                    permissions: PermissionSummary(
                        contacts: .granted, calendars: status, fullDiskAccess: .granted,
                        accessibility: .granted, automation: .onDemand
                    ),
                    phoneNumberMetadataReady: true, bundledSkills: []
                ),
                isInteractiveTTY: true,
                calendarsAfterPrompt: .denied
            )
            let report = try DoctorService(
                environment: environment, registry: registry
            ).evaluate(executionMode: .direct)
            #expect(!report.healthy)
            #expect(environment.requestCalendarsCallCount == 0)
            let authorization = try await AuthorizeService(
                environment: environment, registry: registry
            ).authorize(executionMode: .direct)
            #expect(authorization.prompted.contains("calendars") == (status == .notDetermined))
            #expect(authorization.manualSteps.contains { $0.contains("Calendars") && $0.contains("Full Access") })
        }
    }

    @Test("Calendar Source and default target fields reject whitespace", arguments: [
        #"{"calendar":{"calendars":[{"title":"Studio","source":" "}]}}"#,
        #"{"calendar":{"defaultCalendar":{"title":"Studio","source":""}}}"#,
        #"{"calendar":{"defaultCalendar":{"title":" "}}}"#
    ])
    func invalidCalendarConfig(_ json: String) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(json.utf8).write(to: path)
        defer { try? FileManager.default.removeItem(at: path) }
        do {
            _ = try SmithConfigLoader.load(
                from: path, registry: DomainRegistry(descriptors: [CobbleCalendarDomain.descriptor])
            )
            Issue.record("Expected invalid_config")
        } catch let error as SmithError {
            #expect(error.code == "invalid_config")
            #expect(error.exitCode == .usageError)
        }
    }
}

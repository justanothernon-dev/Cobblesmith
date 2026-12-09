import EventKit
import Foundation
import SmithCore

/// Self-registration descriptor and EventKit permission probes for Apple Calendar.
public enum CobbleCalendarDomain {
    public static func authorizationStatus() -> CalendarsAccessStatus {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .writeOnly: .writeOnly
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .restricted
        }
    }

    public static func requestAccess() async throws -> CalendarsAccessStatus {
        let store = EKEventStore()
        var failed = false
        do {
            _ = try await store.requestFullAccessToEvents()
        } catch {
            failed = true
        }

        let status = authorizationStatus()
        if status == .notDetermined, failed {
            throw SmithError(
                code: "calendars_authorization_failed",
                message: "Could not request Calendars full access.",
                exitCode: .permissionOrGuardBlocked,
                missingPermission: "calendars",
                status: status.rawValue,
                remediation: "Review Calendars Full Access in System Settings > Privacy & Security."
            )
        }
        return status
    }

    public static let descriptor = DomainDescriptor(
        id: "calendar",
        writeLane: "calendar",
        allowDirect: true,
        inspectPermissions: { executionMode, environment in
            let rawStatus: String
            if environment.isLiveEnvironment {
                rawStatus = authorizationStatus().rawValue
            } else if let fixture = environment.fixturePermissionStatus(for: "calendars") {
                rawStatus = fixture
            } else {
                return []
            }
            let status = CalendarsAccessStatus(rawValue: rawStatus) ?? .restricted
            let settingsTarget = executionMode == .permissionHost ? "Cobblesmith.app" : "the app that launched cobble"
            let manualStep = "Enable Full Access for \(settingsTarget) in "
                + "System Settings > Privacy & Security > Calendars."
            let doctorSteps: [String]
            let authorizeSteps: [String]
            switch status {
            case .granted:
                doctorSteps = []
                authorizeSteps = []
            case .notDetermined:
                let command = executionMode == .direct ? "cobble authorize --direct" : "cobble authorize"
                doctorSteps = ["Run \(command) in an interactive terminal to request Calendars full access."]
                authorizeSteps = [manualStep]
            case .writeOnly, .denied, .restricted:
                doctorSteps = [manualStep]
                authorizeSteps = [manualStep]
            }
            return [
                DomainPermissionProbe(
                    key: "calendars",
                    status: status.rawValue,
                    isHealthy: status == .granted,
                    doctorRemediations: doctorSteps,
                    manualAuthorizeSteps: authorizeSteps
                )
            ]
        },
        authorizePermissions: { _, environment in
            let rawStatus: String
            if environment.isLiveEnvironment {
                rawStatus = authorizationStatus().rawValue
            } else if let fixture = environment.fixturePermissionStatus(for: "calendars") {
                rawStatus = fixture
            } else {
                return []
            }
            let shouldPrompt = rawStatus == CalendarsAccessStatus.notDetermined.rawValue
            if shouldPrompt {
                if environment.isLiveEnvironment {
                    _ = try await requestAccess()
                } else {
                    _ = try environment.requestFixturePermission(for: "calendars")
                }
            }
            return [DomainAuthorizeOutcome(promptedKey: "calendarsPrompted", wasPrompted: shouldPrompt)]
        },
        validateConfig: CobbleCalendarConfig.validate,
        makeWarmService: { _ in LiveEventKitCalendarStore() }
    )

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
    }
}

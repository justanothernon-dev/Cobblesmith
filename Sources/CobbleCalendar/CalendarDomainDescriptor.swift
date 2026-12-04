import EventKit
import Foundation
import SmithCore
import Synchronization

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

    public static func requestAccess() throws -> CalendarsAccessStatus {
        let store = EKEventStore()
        let completion = DispatchSemaphore(value: 0)
        let failed = Mutex(false)
        store.requestFullAccessToEvents { _, error in
            failed.withLock { $0 = error != nil }
            completion.signal()
        }
        withExtendedLifetime(store) { completion.wait() }

        let status = authorizationStatus()
        if status == .notDetermined, failed.withLock({ $0 }) {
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
        capabilityLevels: ["r", "rw"],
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
                    _ = try requestAccess()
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

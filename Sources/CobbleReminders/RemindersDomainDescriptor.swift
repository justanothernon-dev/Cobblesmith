import EventKit
import Foundation
import SmithCore
import Synchronization

/// Self-registration descriptor, EventKit permission probes, and config validation for Apple Reminders.
public enum CobbleRemindersDomain {
    // Reminders authorization mapping adapted from openclaw/remindctl (MIT).
    public static func authorizationStatus() -> RemindersAccessStatus {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: .granted
        case .writeOnly: .writeOnly
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .restricted
        }
    }

    public static func requestAccess() throws -> RemindersAccessStatus {
        let store = EKEventStore()
        let completion = DispatchSemaphore(value: 0)
        let failed = Mutex(false)
        store.requestFullAccessToReminders { _, error in
            failed.withLock { $0 = error != nil }
            completion.signal()
        }
        withExtendedLifetime(store) { completion.wait() }

        let status = authorizationStatus()
        if status == .notDetermined, failed.withLock({ $0 }) {
            throw SmithError(
                code: "reminders_authorization_failed",
                message: "Could not request Reminders full access.",
                exitCode: .permissionOrGuardBlocked,
                missingPermission: "reminders",
                status: status.rawValue,
                remediation: "Review Full Access in System Settings > Privacy & Security > Reminders."
            )
        }
        return status
    }

    public static func makeDescriptor(
        healthProvider: (@Sendable () -> RemindersRuntimeHealth?)? = nil
    ) -> DomainDescriptor {
        DomainDescriptor(
            id: "reminders",
            writeLane: "reminders",
            capabilityLevels: ["r", "rw"],
            allowDirect: true,
            inspectPermissions: { executionMode, environment in
                inspectPermissions(executionMode: executionMode, environment: environment)
            },
            authorizePermissions: { _, environment in
                try authorizePermissions(environment: environment)
            },
            validateConfig: { rawData, url in
                try validateConfig(rawData: rawData, url: url)
            },
            makeWarmService: { _ in RemindersSerialActor() },
            inspectDiagnosticsWithView: { _, environment, view in
                inspectDiagnostics(environment: environment, view: view, healthProvider: healthProvider)
            }
        )
    }

    public static let descriptor = makeDescriptor()

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
    }

    private static func inspectPermissions(
        executionMode: DoctorExecutionMode,
        environment: any SystemEnvironment
    ) -> [DomainPermissionProbe] {
        let rawStatus: String
        if environment.isLiveEnvironment {
            rawStatus = authorizationStatus().rawValue
        } else if let fixture = environment.fixturePermissionStatus(for: "reminders") {
            rawStatus = fixture
        } else {
            return []
        }
        let status = RemindersAccessStatus(rawValue: rawStatus) ?? .restricted
        let settingsTarget = executionMode == .permissionHost ? "Cobblesmith.app" : "the app that launched cobble"
        let manualStep = "Enable Full Access for \(settingsTarget) in System Settings > Privacy & Security > Reminders."
        let doctorSteps: [String]
        let authorizeSteps: [String]
        switch status {
        case .granted:
            doctorSteps = []
            authorizeSteps = []
        case .notDetermined:
            let command = executionMode == .direct ? "cobble authorize --direct" : "cobble authorize"
            doctorSteps = ["Run \(command) in an interactive terminal to request Reminders full access."]
            authorizeSteps = [manualStep]
        case .writeOnly, .denied, .restricted:
            doctorSteps = [manualStep]
            authorizeSteps = [manualStep]
        }
        return [
            DomainPermissionProbe(
                key: "reminders",
                status: status.rawValue,
                isHealthy: status == .granted,
                doctorRemediations: doctorSteps,
                manualAuthorizeSteps: authorizeSteps
            )
        ]
    }

    private static func authorizePermissions(environment: any SystemEnvironment) throws -> [DomainAuthorizeOutcome] {
        let rawStatus: String
        if environment.isLiveEnvironment {
            rawStatus = authorizationStatus().rawValue
        } else if let fixture = environment.fixturePermissionStatus(for: "reminders") {
            rawStatus = fixture
        } else {
            return []
        }
        let shouldPrompt = rawStatus == RemindersAccessStatus.notDetermined.rawValue
        if shouldPrompt {
            if environment.isLiveEnvironment {
                _ = try requestAccess()
            } else {
                _ = try environment.requestFixturePermission(for: "reminders")
            }
        }
        return [DomainAuthorizeOutcome(promptedKey: "remindersPrompted", wasPrompted: shouldPrompt)]
    }

    private static func inspectDiagnostics(
        environment: any SystemEnvironment,
        view: OutputView,
        healthProvider: (@Sendable () -> RemindersRuntimeHealth?)?
    ) -> [DomainDoctorDiagnostic] {
        let health: RemindersRuntimeHealth?
        if let healthProvider {
            health = healthProvider()
        } else if environment.isLiveEnvironment {
            health = RemindersRuntimeBridge.probeHealth()
        } else {
            health = nil
        }
        guard let health, let payload = try? SmithRenderer.makeEncoder().encode(health.with(view: view)) else {
            return []
        }
        var remediations: [String] = []
        if !health.frameworkLoaded || !health.missingRequired.isEmpty {
            remediations.append("Check ReminderKit compatibility with this macOS version and update cobble.")
        }
        return [
            DomainDoctorDiagnostic(
                key: "remindersRuntimeHealth",
                payload: payload,
                remediations: remediations
            )
        ]
    }

    private static func validateConfig(rawData: Data, url: URL) throws {
        let reminders: CobbleRemindersConfig
        do {
            reminders = try JSONDecoder().decode(CobbleRemindersConfig.self, from: rawData)
        } catch {
            throw SmithError(
                code: "invalid_config",
                message: "Malformed reminders configuration at \(url.path): \(error.localizedDescription)",
                exitCode: .usageError,
                remediation: "Fix the reminders section in \(url.path) or remove it to use defaults."
            )
        }
        let target = reminders.defaultList
        let targetFields = [("title", target?.title), ("account", target?.account)]
        for (field, value) in targetFields
        where value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            throw SmithError(
                code: "invalid_config",
                message: "reminders.defaultList.\(field) must be non-blank.",
                exitCode: .usageError
            )
        }
        for (field, entries) in [("lists", reminders.lists), ("excludeLists", reminders.excludeLists)] {
            guard let entries else { continue }
            let hasBlank = entries.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if entries.isEmpty || hasBlank {
                throw SmithError(
                    code: "invalid_config",
                    message: "reminders.\(field) must be a non-empty list of non-blank entries.",
                    exitCode: .usageError
                )
            }
        }
    }
}

public extension SmithConfig {
    var reminders: CobbleRemindersConfig? {
        domainConfig(CobbleRemindersConfig.self, for: "reminders")
    }
}

public extension PermissionSummary {
    var reminders: RemindersAccessStatus? {
        self["reminders"].flatMap(RemindersAccessStatus.init(rawValue:))
    }
}

public extension DoctorReport {
    var remindersRuntimeHealth: RemindersRuntimeHealth? {
        diagnostic(RemindersRuntimeHealth.self, forKey: "remindersRuntimeHealth")
    }
}

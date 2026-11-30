import Foundation

/// Read-only diagnostic service backing `granny doctor`.
public struct DoctorService: Sendable {
    private let environment: any SystemEnvironment

    public init(environment: any SystemEnvironment = LiveSystemEnvironment()) {
        self.environment = environment
    }

    public func evaluate(executionMode: DoctorExecutionMode) throws -> DoctorReport {
        let snapshot = environment.inspectSnapshot(executionMode: executionMode)
        let permissions = snapshot.permissions
        let settingsTarget = executionMode == .permissionHost ? "Granny.app" : "the app that launched granny"
        var remediations = permissions.manualSteps(
            for: settingsTarget,
            includeOnDemandAutomation: false,
            includeCalendarsStep: false
        )

        if snapshot.signatureKind == .unsigned || snapshot.signatureKind == .adhoc {
            remediations.append("Install Granny.app signed with a persistent code-signing certificate.")
        }
        if !snapshot.phoneNumberMetadataReady {
            remediations.append("Reinstall granny with its PhoneNumberKit metadata bundle.")
        }
        switch permissions.contacts {
        case .granted:
            break
        case .notDetermined:
            let command = executionMode == .direct ? "granny authorize --direct" : "granny authorize"
            remediations.append("Run \(command) in an interactive terminal to request Contacts access.")
        case .denied, .restricted:
            remediations.append("Review Contacts access for \(settingsTarget) in System Settings > Privacy & Security.")
        }

        switch permissions.calendars {
        case .granted:
            break
        case .notDetermined:
            let command = executionMode == .direct ? "granny authorize --direct" : "granny authorize"
            remediations.append("Run \(command) in an interactive terminal to request Calendars full access.")
        case .writeOnly, .denied, .restricted:
            remediations.append(
                "Enable Full Access for \(settingsTarget) in System Settings > Privacy & Security > Calendars."
            )
        }

        return DoctorReport(snapshot: snapshot, healthy: remediations.isEmpty, remediations: remediations)
    }
}

/// Interactive onboarding service backing `granny authorize`.
public struct AuthorizeService: Sendable {
    private let environment: any SystemEnvironment

    public init(environment: any SystemEnvironment = LiveSystemEnvironment()) {
        self.environment = environment
    }

    /// Call before dispatch as well as in the process that requests privacy grants.
    public func requireInteractiveTTY() throws {
        guard environment.isInteractiveTTY else {
            throw GrannyError(
                code: "interactive_tty_required",
                message: "Authorizing permissions requires an interactive terminal.",
                exitCode: .permissionOrGuardBlocked,
                remediation: "Run granny authorize directly in an interactive terminal session."
            )
        }
    }

    public func authorize(executionMode: DoctorExecutionMode) throws -> AuthorizeReport {
        try requireInteractiveTTY()
        let before = environment.inspectSnapshot(executionMode: executionMode).permissions
        let contactsPrompted = before.contacts == .notDetermined
        if contactsPrompted {
            _ = try environment.requestContactsAccess()
        }
        let calendarsPrompted = before.calendars == .notDetermined
        if calendarsPrompted {
            _ = try environment.requestCalendarsAccess()
        }
        let accessibilityPrompted = before.accessibility != .granted
        if accessibilityPrompted {
            _ = environment.requestAccessibilityAccess()
        }
        let after = environment.inspectSnapshot(executionMode: executionMode).permissions
        let settingsTarget = executionMode == .permissionHost ? "Granny.app" : "the app that launched granny"
        return AuthorizeReport(
            before: before,
            after: after,
            contactsPrompted: contactsPrompted,
            calendarsPrompted: calendarsPrompted,
            accessibilityPrompted: accessibilityPrompted,
            manualSteps: after.manualSteps(for: settingsTarget, includeOnDemandAutomation: true)
        )
    }
}

extension PermissionSummary {
    func manualSteps(
        for settingsTarget: String,
        includeOnDemandAutomation: Bool,
        includeCalendarsStep: Bool = true
    ) -> [String] {
        let settings = "System Settings > Privacy & Security"
        var steps: [String] = []
        if includeCalendarsStep && calendars != .granted {
            steps.append("Enable Full Access for \(settingsTarget) in \(settings) > Calendars.")
        }
        if fullDiskAccess != .granted {
            steps.append("Add or enable \(settingsTarget) in \(settings) > Full Disk Access.")
        }
        if accessibility != .granted {
            steps.append("Add or enable \(settingsTarget) in \(settings) > Accessibility.")
        }
        let automationUnused = automation == .onDemand || automation == .notDetermined
        if automation != .granted && (includeOnDemandAutomation || !automationUnused) {
            steps.append("In \(settings) > Automation, allow \(settingsTarget) to control Messages when listed.")
        }
        return steps
    }
}

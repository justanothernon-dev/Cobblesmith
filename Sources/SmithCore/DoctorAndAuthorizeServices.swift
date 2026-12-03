import Foundation

/// Read-only diagnostic service backing `cobble doctor`.
public struct DoctorService: Sendable {
    private let environment: any SystemEnvironment
    private let remindersHealthProvider: (@Sendable () -> RemindersRuntimeHealth?)?
    private let orphanedMessagesProvider: (@Sendable () -> [Int32])?

    public init(
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        remindersHealthProvider: (@Sendable () -> RemindersRuntimeHealth?)? = nil,
        orphanedMessagesProvider: (@Sendable () -> [Int32])? = nil
    ) {
        self.environment = environment
        self.remindersHealthProvider = remindersHealthProvider
        self.orphanedMessagesProvider = orphanedMessagesProvider
    }

    public func evaluate(executionMode: DoctorExecutionMode) throws -> DoctorReport {
        let snapshot = environment.inspectSnapshot(executionMode: executionMode)
        let permissions = snapshot.permissions
        let settingsTarget = executionMode == .permissionHost ? "Cobblesmith.app" : "the app that launched cobble"
        var remediations = permissions.manualSteps(
            for: settingsTarget,
            includeOnDemandAutomation: false,
            includeEventKitSteps: false,
            photosAuthorizeCommand: executionMode == .direct ? "cobble authorize --direct" : "cobble authorize"
        )

        if snapshot.signatureKind == .unsigned || snapshot.signatureKind == .adhoc {
            remediations.append("Install Cobblesmith.app signed with a persistent code-signing certificate.")
        }
        if !snapshot.phoneNumberMetadataReady {
            remediations.append("Reinstall cobble with its PhoneNumberKit metadata bundle.")
        }
        switch permissions.contacts {
        case .granted:
            break
        case .notDetermined:
            let command = executionMode == .direct ? "cobble authorize --direct" : "cobble authorize"
            remediations.append("Run \(command) in an interactive terminal to request Contacts access.")
        case .denied, .restricted:
            remediations.append("Review Contacts access for \(settingsTarget) in System Settings > Privacy & Security.")
        }

        switch permissions.calendars {
        case .granted:
            break
        case .notDetermined:
            let command = executionMode == .direct ? "cobble authorize --direct" : "cobble authorize"
            remediations.append("Run \(command) in an interactive terminal to request Calendars full access.")
        case .writeOnly, .denied, .restricted:
            remediations.append(
                "Enable Full Access for \(settingsTarget) in System Settings > Privacy & Security > Calendars."
            )
        }

        if let step = permissions.remindersStep(for: settingsTarget, executionMode: executionMode) {
            remediations.append(step)
        }
        let health = remindersHealthProvider?() ?? snapshot.remindersRuntimeHealth
        let orphanedPIDs = Array(Set(orphanedMessagesProvider?() ?? [])).sorted()
        remediations.append(contentsOf: Self.runtimeRemediations(health: health, orphanedPIDs: orphanedPIDs))
        return DoctorReport(
            snapshot: snapshot, remindersRuntimeHealth: health,
            orphanedMessagesPids: orphanedPIDs, healthy: remediations.isEmpty, remediations: remediations
        )
    }

    private static func runtimeRemediations(health: RemindersRuntimeHealth?, orphanedPIDs: [Int32]) -> [String] {
        var steps: [String] = []
        if let health, !health.frameworkLoaded || !health.missingRequired.isEmpty {
            steps.append("Check ReminderKit compatibility with this macOS version and update cobble.")
        }
        if !orphanedPIDs.isEmpty {
            let list = orphanedPIDs.map(String.init).joined(separator: ", ")
            let noun = orphanedPIDs.count == 1 ? "process" : "processes"
            steps.append("Found orphaned hidden Messages \(noun) (PID \(list)). Run cobble stop-host to reclaim.")
        }
        return steps
    }
}

/// Interactive onboarding service backing `cobble authorize`.
public struct AuthorizeService: Sendable {
    private let environment: any SystemEnvironment

    public init(environment: any SystemEnvironment = LiveSystemEnvironment()) {
        self.environment = environment
    }

    /// Call before dispatch as well as in the process that requests privacy grants.
    public func requireInteractiveTTY() throws {
        guard environment.isInteractiveTTY else {
            throw SmithError(
                code: "interactive_tty_required",
                message: "Authorizing permissions requires an interactive terminal.",
                exitCode: .permissionOrGuardBlocked,
                remediation: "Run cobble authorize directly in an interactive terminal session."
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
        let remindersPrompted = before.reminders == .notDetermined
        if remindersPrompted {
            _ = try environment.requestRemindersAccess()
        }
        let photosPrompted = before.photos == .notDetermined
        if photosPrompted {
            _ = try environment.requestPhotosAccess()
        }
        let accessibilityPrompted = before.accessibility != .granted
        if accessibilityPrompted {
            _ = environment.requestAccessibilityAccess()
        }
        let after = environment.inspectSnapshot(executionMode: executionMode).permissions
        let settingsTarget = executionMode == .permissionHost ? "Cobblesmith.app" : "the app that launched cobble"
        return AuthorizeReport(
            before: before,
            after: after,
            contactsPrompted: contactsPrompted,
            calendarsPrompted: calendarsPrompted,
            remindersPrompted: remindersPrompted,
            photosPrompted: photosPrompted,
            accessibilityPrompted: accessibilityPrompted,
            manualSteps: after.manualSteps(for: settingsTarget, includeOnDemandAutomation: true)
        )
    }
}

private extension PermissionSummary {
    func remindersStep(for target: String, executionMode: DoctorExecutionMode? = nil) -> String? {
        guard reminders != .granted else { return nil }
        if reminders == .notDetermined, let executionMode {
            let command = executionMode == .direct ? "cobble authorize --direct" : "cobble authorize"
            return "Run \(command) in an interactive terminal to request Reminders full access."
        }
        return "Enable Full Access for \(target) in System Settings > Privacy & Security > Reminders."
    }

    func manualSteps(
        for settingsTarget: String,
        includeOnDemandAutomation: Bool,
        includeEventKitSteps: Bool = true,
        photosAuthorizeCommand: String? = nil
    ) -> [String] {
        let settings = "System Settings > Privacy & Security"
        var steps: [String] = []
        if includeEventKitSteps && calendars != .granted {
            steps.append("Enable Full Access for \(settingsTarget) in \(settings) > Calendars.")
        }
        if includeEventKitSteps, let step = remindersStep(for: settingsTarget) {
            steps.append(step)
        }
        if photos == .notDetermined, let command = photosAuthorizeCommand {
            steps.append("Run \(command) in an interactive terminal to request Photos Read/Write access.")
        } else if photos != .granted {
            steps.append("Enable Full Access for \(settingsTarget) in \(settings) > Photos.")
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

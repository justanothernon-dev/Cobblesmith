import Foundation

/// Classification of the active binary or Permission Host code signature.
public enum SignatureKind: String, Codable, Sendable, Equatable {
    case localCertificate = "local_certificate"
    case developerID = "developer_id"
    case adhoc
    case unsigned
}

/// Read-only status of a macOS privacy grant without triggering OS prompts.
public enum TCCGrantState: String, Codable, Sendable, Equatable {
    case granted
    case notDetermined = "not_determined"
    case denied
    case restricted
    case unknown
    case onDemand = "on_demand"
}

/// Execution mode reported by `granny doctor`.
public enum DoctorExecutionMode: String, Codable, Sendable, Equatable {
    case permissionHost = "permission_host"
    case direct
}

/// Read-only authorization state for Apple Calendars access without triggering OS prompts.
public enum CalendarsAccessStatus: String, Codable, Sendable, Equatable {
    case granted
    case writeOnly = "write_only"
    case notDetermined = "not_determined"
    case denied
    case restricted
}

/// Summary of privacy grant states across macOS TCC domains.
public struct PermissionSummary: Codable, Sendable, Equatable {
    public let contacts: ContactsAccessStatus
    public let calendars: CalendarsAccessStatus
    public let reminders: RemindersAccessStatus
    public let fullDiskAccess: TCCGrantState
    public let accessibility: TCCGrantState
    public let automation: TCCGrantState

    public init(
        contacts: ContactsAccessStatus,
        calendars: CalendarsAccessStatus = .granted,
        reminders: RemindersAccessStatus = .granted,
        fullDiskAccess: TCCGrantState,
        accessibility: TCCGrantState,
        automation: TCCGrantState
    ) {
        self.contacts = contacts
        self.calendars = calendars
        self.reminders = reminders
        self.fullDiskAccess = fullDiskAccess
        self.accessibility = accessibility
        self.automation = automation
    }
}

/// Point-in-time read-only snapshot inspected by `DoctorService` and `AuthorizeService`.
public struct SystemSnapshot: Codable, Sendable, Equatable {
    public let bundleIdentifier: String?
    public let appBundlePath: String?
    public let executionMode: DoctorExecutionMode
    public let signatureKind: SignatureKind
    public let signingIdentity: String?
    public let entitlements: [String]
    public let permissions: PermissionSummary
    public let phoneNumberMetadataReady: Bool
    public let bundledSkills: [String]
    public let remindersRuntimeHealth: RemindersRuntimeHealth?

    public init(
        bundleIdentifier: String?,
        appBundlePath: String?,
        executionMode: DoctorExecutionMode,
        signatureKind: SignatureKind,
        signingIdentity: String?,
        entitlements: [String],
        permissions: PermissionSummary,
        phoneNumberMetadataReady: Bool,
        bundledSkills: [String],
        remindersRuntimeHealth: RemindersRuntimeHealth? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.appBundlePath = appBundlePath
        self.executionMode = executionMode
        self.signatureKind = signatureKind
        self.signingIdentity = signingIdentity
        self.entitlements = entitlements
        self.permissions = permissions
        self.phoneNumberMetadataReady = phoneNumberMetadataReady
        self.bundledSkills = bundledSkills
        self.remindersRuntimeHealth = remindersRuntimeHealth
    }
}

/// Seam abstracting read-only macOS environment probes and interactive permission authorization.
public protocol SystemEnvironment: Sendable {
    var isInteractiveTTY: Bool { get }
    func inspectSnapshot(executionMode: DoctorExecutionMode) -> SystemSnapshot
    func requestContactsAccess() throws -> ContactsAccessStatus
    func requestCalendarsAccess() throws -> CalendarsAccessStatus
    func requestRemindersAccess() throws -> RemindersAccessStatus
    /// Shows the system Accessibility prompt; only `granny authorize` may call this.
    func requestAccessibilityAccess() -> TCCGrantState
}

public extension SystemEnvironment {
    func requestRemindersAccess() throws -> RemindersAccessStatus {
        throw GrannyError(code: "reminders_authorization_unavailable",
                          message: "This environment cannot request Reminders access.",
                          exitCode: .permissionOrGuardBlocked)
    }
}

/// Structured result emitted by `granny doctor`.
public struct DoctorReport: Codable, Sendable, Equatable {
    public let executionMode: DoctorExecutionMode
    public let bundleIdentifier: String?
    public let appBundlePath: String?
    public let signatureKind: SignatureKind
    public let signingIdentity: String?
    public let entitlements: [String]
    public let permissions: PermissionSummary
    public let phoneNumberMetadataReady: Bool
    public let bundledSkills: [String]
    public let remindersRuntimeHealth: RemindersRuntimeHealth?
    public let version: String
    public let commit: String
    public let healthy: Bool
    public let remediations: [String]

    public init(
        snapshot: SystemSnapshot,
        remindersRuntimeHealth: RemindersRuntimeHealth? = nil,
        version: String = GrannyCore.version,
        commit: String = GrannyCore.buildCommit,
        healthy: Bool,
        remediations: [String]
    ) {
        self.executionMode = snapshot.executionMode
        self.bundleIdentifier = snapshot.bundleIdentifier
        self.appBundlePath = snapshot.appBundlePath
        self.signatureKind = snapshot.signatureKind
        self.signingIdentity = snapshot.signingIdentity
        self.entitlements = snapshot.entitlements
        self.permissions = snapshot.permissions
        self.phoneNumberMetadataReady = snapshot.phoneNumberMetadataReady
        self.bundledSkills = snapshot.bundledSkills
        self.remindersRuntimeHealth = remindersRuntimeHealth ?? snapshot.remindersRuntimeHealth
        self.version = version
        self.commit = commit
        self.healthy = healthy
        self.remediations = remediations
    }
}

/// Structured result emitted by `granny authorize`.
public struct AuthorizeReport: Codable, Sendable, Equatable {
    public let before: PermissionSummary
    public let after: PermissionSummary
    public let contactsPrompted: Bool
    public let calendarsPrompted: Bool
    public let remindersPrompted: Bool
    public let accessibilityPrompted: Bool
    public let manualSteps: [String]

    public init(
        before: PermissionSummary,
        after: PermissionSummary,
        contactsPrompted: Bool,
        calendarsPrompted: Bool = false,
        remindersPrompted: Bool = false,
        accessibilityPrompted: Bool,
        manualSteps: [String]
    ) {
        self.before = before
        self.after = after
        self.contactsPrompted = contactsPrompted
        self.calendarsPrompted = calendarsPrompted
        self.remindersPrompted = remindersPrompted
        self.accessibilityPrompted = accessibilityPrompted
        self.manualSteps = manualSteps
    }
}

/// Read-only diagnostic service backing `granny doctor`.
public struct DoctorService: Sendable {
    private let environment: any SystemEnvironment
    private let remindersHealthProvider: (@Sendable () -> RemindersRuntimeHealth?)?

    public init(
        environment: any SystemEnvironment = LiveSystemEnvironment(),
        remindersHealthProvider: (@Sendable () -> RemindersRuntimeHealth?)? = nil
    ) {
        self.environment = environment
        self.remindersHealthProvider = remindersHealthProvider
    }

    public func evaluate(executionMode: DoctorExecutionMode) throws -> DoctorReport {
        let snapshot = environment.inspectSnapshot(executionMode: executionMode)
        let permissions = snapshot.permissions
        let settingsTarget = executionMode == .permissionHost ? "Granny.app" : "the app that launched granny"
        var remediations = permissions.manualSteps(
            for: settingsTarget,
            includeOnDemandAutomation: false,
            includeEventKitSteps: false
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

        if let step = permissions.remindersStep(for: settingsTarget, executionMode: executionMode) {
            remediations.append(step)
        }
        let health = remindersHealthProvider?() ?? snapshot.remindersRuntimeHealth
        if let health, !health.frameworkLoaded || !health.missingRequired.isEmpty {
            remediations.append("Check ReminderKit compatibility with this macOS version and update granny.")
        }
        return DoctorReport(
            snapshot: snapshot, remindersRuntimeHealth: health,
            healthy: remediations.isEmpty, remediations: remediations
        )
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
        let remindersPrompted = before.reminders == .notDetermined
        if remindersPrompted {
            _ = try environment.requestRemindersAccess()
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
            remindersPrompted: remindersPrompted,
            accessibilityPrompted: accessibilityPrompted,
            manualSteps: after.manualSteps(for: settingsTarget, includeOnDemandAutomation: true)
        )
    }
}

private extension PermissionSummary {
    func remindersStep(for target: String, executionMode: DoctorExecutionMode? = nil) -> String? {
        guard reminders != .granted else { return nil }
        if reminders == .notDetermined, let executionMode {
            let command = executionMode == .direct ? "granny authorize --direct" : "granny authorize"
            return "Run \(command) in an interactive terminal to request Reminders full access."
        }
        return "Enable Full Access for \(target) in System Settings > Privacy & Security > Reminders."
    }

    func manualSteps(
        for settingsTarget: String,
        includeOnDemandAutomation: Bool,
        includeEventKitSteps: Bool = true
    ) -> [String] {
        let settings = "System Settings > Privacy & Security"
        var steps: [String] = []
        if includeEventKitSteps && calendars != .granted {
            steps.append("Enable Full Access for \(settingsTarget) in \(settings) > Calendars.")
        }
        if includeEventKitSteps, let step = remindersStep(for: settingsTarget) {
            steps.append(step)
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

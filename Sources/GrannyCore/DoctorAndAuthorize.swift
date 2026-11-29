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
    public let fullDiskAccess: TCCGrantState
    public let accessibility: TCCGrantState
    public let automation: TCCGrantState

    public init(
        contacts: ContactsAccessStatus,
        calendars: CalendarsAccessStatus = .granted,
        fullDiskAccess: TCCGrantState,
        accessibility: TCCGrantState,
        automation: TCCGrantState
    ) {
        self.contacts = contacts
        self.calendars = calendars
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

    public init(
        bundleIdentifier: String?,
        appBundlePath: String?,
        executionMode: DoctorExecutionMode,
        signatureKind: SignatureKind,
        signingIdentity: String?,
        entitlements: [String],
        permissions: PermissionSummary,
        phoneNumberMetadataReady: Bool,
        bundledSkills: [String]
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
    }
}

/// Seam abstracting read-only macOS environment probes and interactive permission authorization.
public protocol SystemEnvironment: Sendable {
    var isInteractiveTTY: Bool { get }
    func inspectSnapshot(executionMode: DoctorExecutionMode) -> SystemSnapshot
    func requestContactsAccess() throws -> ContactsAccessStatus
    func requestCalendarsAccess() throws -> CalendarsAccessStatus
    /// Shows the system Accessibility prompt; only `granny authorize` may call this.
    func requestAccessibilityAccess() -> TCCGrantState
}

/// Deterministic fixture SystemEnvironment for testing `doctor` and `authorize`.
public final class FixtureSystemEnvironment: SystemEnvironment, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshotValue: SystemSnapshot
    private var interactiveValue: Bool
    private var contactsAfterPrompt: ContactsAccessStatus
    private var calendarsAfterPrompt: CalendarsAccessStatus
    private var accessibilityAfterPrompt: TCCGrantState
    public private(set) var requestContactsCallCount = 0
    public private(set) var requestCalendarsCallCount = 0
    public private(set) var requestAccessibilityCallCount = 0

    public init(
        snapshot: SystemSnapshot,
        isInteractiveTTY: Bool = false,
        contactsAfterPrompt: ContactsAccessStatus = .granted,
        calendarsAfterPrompt: CalendarsAccessStatus = .granted,
        accessibilityAfterPrompt: TCCGrantState = .granted
    ) {
        self.snapshotValue = snapshot
        self.interactiveValue = isInteractiveTTY
        self.contactsAfterPrompt = contactsAfterPrompt
        self.calendarsAfterPrompt = calendarsAfterPrompt
        self.accessibilityAfterPrompt = accessibilityAfterPrompt
    }

    public var isInteractiveTTY: Bool {
        lock.lock()
        defer { lock.unlock() }
        return interactiveValue
    }

    public func inspectSnapshot(executionMode: DoctorExecutionMode) -> SystemSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return SystemSnapshot(
            bundleIdentifier: snapshotValue.bundleIdentifier,
            appBundlePath: snapshotValue.appBundlePath,
            executionMode: executionMode,
            signatureKind: snapshotValue.signatureKind,
            signingIdentity: snapshotValue.signingIdentity,
            entitlements: snapshotValue.entitlements,
            permissions: snapshotValue.permissions,
            phoneNumberMetadataReady: snapshotValue.phoneNumberMetadataReady,
            bundledSkills: snapshotValue.bundledSkills
        )
    }

    public func requestContactsAccess() throws -> ContactsAccessStatus {
        lock.lock()
        defer { lock.unlock() }
        requestContactsCallCount += 1
        let permissions = snapshotValue.permissions
        replacePermissions(PermissionSummary(
            contacts: contactsAfterPrompt,
            calendars: permissions.calendars,
            fullDiskAccess: permissions.fullDiskAccess,
            accessibility: permissions.accessibility,
            automation: permissions.automation
        ))
        return contactsAfterPrompt
    }

    public func requestCalendarsAccess() throws -> CalendarsAccessStatus {
        lock.lock()
        defer { lock.unlock() }
        requestCalendarsCallCount += 1
        let permissions = snapshotValue.permissions
        replacePermissions(PermissionSummary(
            contacts: permissions.contacts,
            calendars: calendarsAfterPrompt,
            fullDiskAccess: permissions.fullDiskAccess,
            accessibility: permissions.accessibility,
            automation: permissions.automation
        ))
        return calendarsAfterPrompt
    }

    public func requestAccessibilityAccess() -> TCCGrantState {
        lock.lock()
        defer { lock.unlock() }
        requestAccessibilityCallCount += 1
        let permissions = snapshotValue.permissions
        replacePermissions(PermissionSummary(
            contacts: permissions.contacts,
            calendars: permissions.calendars,
            fullDiskAccess: permissions.fullDiskAccess,
            accessibility: accessibilityAfterPrompt,
            automation: permissions.automation
        ))
        return accessibilityAfterPrompt
    }

    private func replacePermissions(_ updatedPermissions: PermissionSummary) {
        snapshotValue = SystemSnapshot(
            bundleIdentifier: snapshotValue.bundleIdentifier,
            appBundlePath: snapshotValue.appBundlePath,
            executionMode: snapshotValue.executionMode,
            signatureKind: snapshotValue.signatureKind,
            signingIdentity: snapshotValue.signingIdentity,
            entitlements: snapshotValue.entitlements,
            permissions: updatedPermissions,
            phoneNumberMetadataReady: snapshotValue.phoneNumberMetadataReady,
            bundledSkills: snapshotValue.bundledSkills
        )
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
    public let version: String
    public let commit: String
    public let healthy: Bool
    public let remediations: [String]

    public init(
        snapshot: SystemSnapshot,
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
    public let accessibilityPrompted: Bool
    public let manualSteps: [String]

    public init(
        before: PermissionSummary,
        after: PermissionSummary,
        contactsPrompted: Bool,
        calendarsPrompted: Bool = false,
        accessibilityPrompted: Bool,
        manualSteps: [String]
    ) {
        self.before = before
        self.after = after
        self.contactsPrompted = contactsPrompted
        self.calendarsPrompted = calendarsPrompted
        self.accessibilityPrompted = accessibilityPrompted
        self.manualSteps = manualSteps
    }
}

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

private extension PermissionSummary {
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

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

/// Read-only authorization state for Apple Photos Read/Write access without triggering OS prompts.
public enum PhotosAccessStatus: String, Codable, Sendable, Equatable {
    case granted
    case limited
    case addOnly = "add_only"
    case notDetermined = "not_determined"
    case denied
    case restricted
}

/// Summary of privacy grant states across macOS TCC domains.
public struct PermissionSummary: Codable, Sendable, Equatable {
    public let contacts: ContactsAccessStatus
    public let calendars: CalendarsAccessStatus
    public let reminders: RemindersAccessStatus
    public let photos: PhotosAccessStatus
    public let fullDiskAccess: TCCGrantState
    public let accessibility: TCCGrantState
    public let automation: TCCGrantState

    public init(
        contacts: ContactsAccessStatus,
        calendars: CalendarsAccessStatus = .granted,
        reminders: RemindersAccessStatus = .granted,
        photos: PhotosAccessStatus = .granted,
        fullDiskAccess: TCCGrantState,
        accessibility: TCCGrantState,
        automation: TCCGrantState
    ) {
        self.contacts = contacts
        self.calendars = calendars
        self.reminders = reminders
        self.photos = photos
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
    func requestPhotosAccess() throws -> PhotosAccessStatus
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
    public let orphanedMessagesPids: [Int32]
    public let version: String
    public let commit: String
    public let healthy: Bool
    public let remediations: [String]

    public init(
        snapshot: SystemSnapshot,
        remindersRuntimeHealth: RemindersRuntimeHealth? = nil,
        orphanedMessagesPids: [Int32] = [],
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
        self.orphanedMessagesPids = orphanedMessagesPids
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
    public let photosPrompted: Bool
    public let accessibilityPrompted: Bool
    public let manualSteps: [String]

    public init(
        before: PermissionSummary,
        after: PermissionSummary,
        contactsPrompted: Bool,
        calendarsPrompted: Bool = false,
        remindersPrompted: Bool = false,
        photosPrompted: Bool = false,
        accessibilityPrompted: Bool,
        manualSteps: [String]
    ) {
        self.before = before
        self.after = after
        self.contactsPrompted = contactsPrompted
        self.calendarsPrompted = calendarsPrompted
        self.remindersPrompted = remindersPrompted
        self.photosPrompted = photosPrompted
        self.accessibilityPrompted = accessibilityPrompted
        self.manualSteps = manualSteps
    }
}

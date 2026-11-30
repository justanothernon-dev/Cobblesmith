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
    public let photos: PhotosAccessStatus
    public let fullDiskAccess: TCCGrantState
    public let accessibility: TCCGrantState
    public let automation: TCCGrantState

    public init(
        contacts: ContactsAccessStatus,
        calendars: CalendarsAccessStatus = .granted,
        photos: PhotosAccessStatus = .granted,
        fullDiskAccess: TCCGrantState,
        accessibility: TCCGrantState,
        automation: TCCGrantState
    ) {
        self.contacts = contacts
        self.calendars = calendars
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
    func requestPhotosAccess() throws -> PhotosAccessStatus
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
    private var photosAfterPrompt: PhotosAccessStatus
    private var accessibilityAfterPrompt: TCCGrantState
    public private(set) var requestContactsCallCount = 0
    public private(set) var requestCalendarsCallCount = 0
    public private(set) var requestPhotosCallCount = 0
    public private(set) var requestAccessibilityCallCount = 0

    public init(
        snapshot: SystemSnapshot,
        isInteractiveTTY: Bool = false,
        contactsAfterPrompt: ContactsAccessStatus = .granted,
        calendarsAfterPrompt: CalendarsAccessStatus = .granted,
        photosAfterPrompt: PhotosAccessStatus = .granted,
        accessibilityAfterPrompt: TCCGrantState = .granted
    ) {
        self.snapshotValue = snapshot
        self.interactiveValue = isInteractiveTTY
        self.contactsAfterPrompt = contactsAfterPrompt
        self.calendarsAfterPrompt = calendarsAfterPrompt
        self.photosAfterPrompt = photosAfterPrompt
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
            photos: permissions.photos,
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
            photos: permissions.photos,
            fullDiskAccess: permissions.fullDiskAccess,
            accessibility: permissions.accessibility,
            automation: permissions.automation
        ))
        return calendarsAfterPrompt
    }

    public func requestPhotosAccess() throws -> PhotosAccessStatus {
        lock.lock()
        defer { lock.unlock() }
        requestPhotosCallCount += 1
        let permissions = snapshotValue.permissions
        replacePermissions(PermissionSummary(
            contacts: permissions.contacts,
            calendars: permissions.calendars,
            photos: photosAfterPrompt,
            fullDiskAccess: permissions.fullDiskAccess,
            accessibility: permissions.accessibility,
            automation: permissions.automation
        ))
        return photosAfterPrompt
    }

    public func requestAccessibilityAccess() -> TCCGrantState {
        lock.lock()
        defer { lock.unlock() }
        requestAccessibilityCallCount += 1
        let permissions = snapshotValue.permissions
        replacePermissions(PermissionSummary(
            contacts: permissions.contacts,
            calendars: permissions.calendars,
            photos: permissions.photos,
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
    public let photosPrompted: Bool
    public let accessibilityPrompted: Bool
    public let manualSteps: [String]

    public init(
        before: PermissionSummary,
        after: PermissionSummary,
        contactsPrompted: Bool,
        calendarsPrompted: Bool = false,
        photosPrompted: Bool = false,
        accessibilityPrompted: Bool,
        manualSteps: [String]
    ) {
        self.before = before
        self.after = after
        self.contactsPrompted = contactsPrompted
        self.calendarsPrompted = calendarsPrompted
        self.photosPrompted = photosPrompted
        self.accessibilityPrompted = accessibilityPrompted
        self.manualSteps = manualSteps
    }
}

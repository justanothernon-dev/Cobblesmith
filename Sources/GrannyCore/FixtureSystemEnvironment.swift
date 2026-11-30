import Foundation

/// Deterministic fixture SystemEnvironment for testing `doctor` and `authorize`.
public final class FixtureSystemEnvironment: SystemEnvironment, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshotValue: SystemSnapshot
    private var interactiveValue: Bool
    private var contactsAfterPrompt: ContactsAccessStatus
    private var calendarsAfterPrompt: CalendarsAccessStatus
    private var remindersAfterPrompt: RemindersAccessStatus
    private var photosAfterPrompt: PhotosAccessStatus
    private var accessibilityAfterPrompt: TCCGrantState
    public private(set) var requestContactsCallCount = 0
    public private(set) var requestCalendarsCallCount = 0
    public private(set) var requestRemindersCallCount = 0
    public private(set) var requestPhotosCallCount = 0
    public private(set) var requestAccessibilityCallCount = 0

    public init(
        snapshot: SystemSnapshot,
        isInteractiveTTY: Bool = false,
        contactsAfterPrompt: ContactsAccessStatus = .granted,
        calendarsAfterPrompt: CalendarsAccessStatus = .granted,
        remindersAfterPrompt: RemindersAccessStatus = .granted,
        photosAfterPrompt: PhotosAccessStatus = .granted,
        accessibilityAfterPrompt: TCCGrantState = .granted
    ) {
        self.snapshotValue = snapshot
        self.interactiveValue = isInteractiveTTY
        self.contactsAfterPrompt = contactsAfterPrompt
        self.calendarsAfterPrompt = calendarsAfterPrompt
        self.remindersAfterPrompt = remindersAfterPrompt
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
            bundledSkills: snapshotValue.bundledSkills,
            remindersRuntimeHealth: snapshotValue.remindersRuntimeHealth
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
            reminders: permissions.reminders,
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
            reminders: permissions.reminders,
            photos: permissions.photos,
            fullDiskAccess: permissions.fullDiskAccess,
            accessibility: permissions.accessibility,
            automation: permissions.automation
        ))
        return calendarsAfterPrompt
    }

    public func requestRemindersAccess() throws -> RemindersAccessStatus {
        lock.lock()
        defer { lock.unlock() }
        requestRemindersCallCount += 1
        let permissions = snapshotValue.permissions
        replacePermissions(PermissionSummary(
            contacts: permissions.contacts,
            calendars: permissions.calendars,
            reminders: remindersAfterPrompt,
            photos: permissions.photos,
            fullDiskAccess: permissions.fullDiskAccess,
            accessibility: permissions.accessibility,
            automation: permissions.automation
        ))
        return remindersAfterPrompt
    }

    public func requestPhotosAccess() throws -> PhotosAccessStatus {
        lock.lock()
        defer { lock.unlock() }
        requestPhotosCallCount += 1
        let permissions = snapshotValue.permissions
        replacePermissions(PermissionSummary(
            contacts: permissions.contacts,
            calendars: permissions.calendars,
            reminders: permissions.reminders,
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
            reminders: permissions.reminders,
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
            bundledSkills: snapshotValue.bundledSkills,
            remindersRuntimeHealth: snapshotValue.remindersRuntimeHealth
        )
    }
}

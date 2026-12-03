import Foundation

/// Deterministic fixture SystemEnvironment for testing `doctor` and `authorize`.
public final class FixtureSystemEnvironment: SystemEnvironment, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshotValue: SystemSnapshot
    private var interactiveValue: Bool
    private var afterPromptValues: [String: String]
    private var requestCallCounts: [String: Int] = [:]

    public var requestContactsCallCount: Int { requestCallCount(for: "contacts") }
    public var requestCalendarsCallCount: Int { requestCallCount(for: "calendars") }
    public var requestRemindersCallCount: Int { requestCallCount(for: "reminders") }
    public var requestPhotosCallCount: Int { requestCallCount(for: "photos") }
    public var requestAccessibilityCallCount: Int { requestCallCount(for: "accessibility") }

    public var isLiveEnvironment: Bool { false }

    public init(
        snapshot: SystemSnapshot,
        isInteractiveTTY: Bool = false,
        contactsAfterPrompt: ContactsAccessStatus = .granted,
        calendarsAfterPrompt: CalendarsAccessStatus = .granted,
        photosAfterPrompt: PhotosAccessStatus = .granted,
        accessibilityAfterPrompt: TCCGrantState = .granted,
        afterPromptValues: [String: String] = [:]
    ) {
        self.snapshotValue = snapshot
        self.interactiveValue = isInteractiveTTY
        var merged = afterPromptValues
        if merged["contacts"] == nil { merged["contacts"] = contactsAfterPrompt.rawValue }
        if merged["calendars"] == nil { merged["calendars"] = calendarsAfterPrompt.rawValue }
        if merged["photos"] == nil { merged["photos"] = photosAfterPrompt.rawValue }
        if merged["accessibility"] == nil { merged["accessibility"] = accessibilityAfterPrompt.rawValue }
        self.afterPromptValues = merged
    }

    public func requestCallCount(for key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return requestCallCounts[key] ?? 0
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

    public func fixturePermissionStatus(for key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return snapshotValue.permissions[key]
    }

    public func requestFixturePermission(for key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        requestCallCounts[key, default: 0] += 1
        let updated = afterPromptValues[key] ?? "granted"
        var permissions = snapshotValue.permissions
        permissions[key] = updated
        replacePermissionsLocked(permissions)
        return updated
    }

    public func requestContactsAccess() throws -> ContactsAccessStatus {
        let updated = try requestFixturePermission(for: "contacts") ?? ContactsAccessStatus.granted.rawValue
        return ContactsAccessStatus(rawValue: updated) ?? .granted
    }

    public func requestAccessibilityAccess() -> TCCGrantState {
        let updated = (try? requestFixturePermission(for: "accessibility")) ?? TCCGrantState.granted.rawValue
        return TCCGrantState(rawValue: updated) ?? .granted
    }

    private func replacePermissionsLocked(_ updatedPermissions: PermissionSummary) {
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

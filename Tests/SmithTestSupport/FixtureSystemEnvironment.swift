import Foundation
import SmithCore

/// Deterministic fixture SystemEnvironment for testing `doctor` and `authorize`.
package final class FixtureSystemEnvironment: SystemEnvironment, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshotValue: SystemSnapshot
    private var interactiveValue: Bool
    private var afterPromptValues: [String: String]
    private var requestCallCounts: [String: Int] = [:]

    package var requestContactsCallCount: Int { requestCallCount(for: "contacts") }
    package var requestCalendarsCallCount: Int { requestCallCount(for: "calendars") }
    package var requestRemindersCallCount: Int { requestCallCount(for: "reminders") }
    package var requestPhotosCallCount: Int { requestCallCount(for: "photos") }
    package var requestAccessibilityCallCount: Int { requestCallCount(for: "accessibility") }

    package var isLiveEnvironment: Bool { false }

    package init(
        snapshot: SystemSnapshot,
        isInteractiveTTY: Bool = false,
        contactsAfterPrompt: ContactsAccessStatus = .granted,
        calendarsAfterPrompt: CalendarsAccessStatus = .granted,
        photosAfterPrompt: PhotosAccessStatus = .granted,
        accessibilityAfterPrompt: TCCGrantState? = nil,
        afterPromptValues: [String: String] = [:]
    ) {
        self.snapshotValue = snapshot
        self.interactiveValue = isInteractiveTTY
        var merged = afterPromptValues
        if merged["contacts"] == nil { merged["contacts"] = contactsAfterPrompt.rawValue }
        if merged["calendars"] == nil { merged["calendars"] = calendarsAfterPrompt.rawValue }
        if merged["photos"] == nil { merged["photos"] = photosAfterPrompt.rawValue }
        if merged["accessibility"] == nil {
            merged["accessibility"] = (accessibilityAfterPrompt ?? snapshot.permissions.accessibility).rawValue
        }
        self.afterPromptValues = merged
    }

    package func requestCallCount(for key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return requestCallCounts[key] ?? 0
    }

    package var isInteractiveTTY: Bool {
        lock.lock()
        defer { lock.unlock() }
        return interactiveValue
    }

    package func inspectSnapshot(executionMode: DoctorExecutionMode) -> SystemSnapshot {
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

    package func fixturePermissionStatus(for key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return snapshotValue.permissions[key]
    }

    package func requestFixturePermission(for key: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        requestCallCounts[key, default: 0] += 1
        let updated = afterPromptValues[key] ?? "granted"
        var permissions = snapshotValue.permissions
        permissions[key] = updated
        replacePermissionsLocked(permissions)
        return updated
    }

    package func requestContactsAccess() throws -> ContactsAccessStatus {
        let updated = try requestFixturePermission(for: "contacts") ?? ContactsAccessStatus.granted.rawValue
        return ContactsAccessStatus(rawValue: updated) ?? .granted
    }

    package func requestAccessibilityAccess() -> TCCGrantState {
        let updated = (try? requestFixturePermission(for: "accessibility")) ?? TCCGrantState.granted.rawValue
        return TCCGrantState(rawValue: updated) ?? .granted
    }

    package func automationAccess(bundleIdentifier: String) -> TCCGrantState {
        let status = fixturePermissionStatus(for: Self.automationKey(for: bundleIdentifier))
        return status.flatMap(TCCGrantState.init(rawValue:)) ?? .onDemand
    }

    package func requestAutomationAccess(bundleIdentifier: String) -> TCCGrantState {
        let updated = try? requestFixturePermission(for: Self.automationKey(for: bundleIdentifier))
        return updated.flatMap(TCCGrantState.init(rawValue:)) ?? .granted
    }

    private static func automationKey(for bundleIdentifier: String) -> String {
        switch bundleIdentifier {
        case "com.apple.MobileSMS": "automation"
        case "com.apple.Notes": "notesAutomation"
        default: "automation:\(bundleIdentifier)"
        }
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

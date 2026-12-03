import Contacts
import Foundation
import SmithCore
import SmithIdentity
import Synchronization

/// Self-registration descriptor for Apple Contacts.
public enum CobbleContactsDomain {
    public static func requestAccess() throws -> ContactsAccessStatus {
        let store = CNContactStore()
        let completion = DispatchSemaphore(value: 0)
        let failure = Mutex<String?>(nil)
        // Contacts invokes the completion handler on an arbitrary queue.
        store.requestAccess(for: .contacts) { _, error in
            failure.withLock { $0 = error?.localizedDescription }
            completion.signal()
        }
        withExtendedLifetime(store) { completion.wait() }

        let status = LiveContactStore().authorizationStatus()
        if status == .notDetermined, let message = failure.withLock({ $0 }) {
            throw SmithError(
                code: "contacts_authorization_failed",
                message: "Could not request Contacts access: \(message)",
                exitCode: .permissionOrGuardBlocked,
                missingPermission: "contacts",
                status: status.rawValue,
                remediation: "Review Contacts access in System Settings > Privacy & Security."
            )
        }
        return status
    }

    public static let descriptor = DomainDescriptor(
        id: "contacts",
        writeLane: "contacts",
        capabilityLevels: ["r", "rw"],
        allowDirect: true,
        inspectPermissions: { executionMode, environment in
            let rawStatus: String
            if environment.isLiveEnvironment {
                rawStatus = LiveContactStore().authorizationStatus().rawValue
            } else if let fixture = environment.fixturePermissionStatus(for: "contacts") {
                rawStatus = fixture
            } else {
                return []
            }
            let status = ContactsAccessStatus(rawValue: rawStatus) ?? .notDetermined
            let settingsTarget = executionMode == .permissionHost ? "Cobblesmith.app" : "the app that launched cobble"
            let remediations: [String]
            switch status {
            case .granted:
                remediations = []
            case .notDetermined:
                let command = executionMode == .direct ? "cobble authorize --direct" : "cobble authorize"
                remediations = ["Run \(command) in an interactive terminal to request Contacts access."]
            case .denied, .restricted:
                remediations = ["Review Contacts access for \(settingsTarget) in System Settings > Privacy & Security."]
            }
            return [
                DomainPermissionProbe(
                    key: "contacts",
                    status: status.rawValue,
                    isHealthy: status == .granted,
                    doctorRemediations: remediations,
                    manualAuthorizeSteps: []
                )
            ]
        },
        authorizePermissions: { _, environment in
            let rawStatus: String
            if environment.isLiveEnvironment {
                rawStatus = LiveContactStore().authorizationStatus().rawValue
            } else if let fixture = environment.fixturePermissionStatus(for: "contacts") {
                rawStatus = fixture
            } else {
                return []
            }
            let shouldPrompt = rawStatus == ContactsAccessStatus.notDetermined.rawValue
            if shouldPrompt {
                if environment.isLiveEnvironment {
                    _ = try requestAccess()
                } else {
                    _ = try environment.requestContactsAccess()
                }
            }
            return [DomainAuthorizeOutcome(promptedKey: "contactsPrompted", wasPrompted: shouldPrompt)]
        }
    )

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
    }
}

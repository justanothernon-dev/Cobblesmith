import Foundation
import Photos
import SmithCore

/// Self-registration descriptor and PhotoKit permission probes for Apple Photos.
public enum CobblePhotosDomain {
    public static func authorizationStatus() -> PhotosAccessStatus {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized: return .granted
        case .limited: return .limited
        case .restricted: return .restricted
        case .denied, .notDetermined:
            if PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized { return .addOnly }
            return status == .denied ? .denied : .notDetermined
        @unknown default: return .restricted
        }
    }

    public static func requestAccess() -> PhotosAccessStatus {
        let completion = DispatchSemaphore(value: 0)
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in completion.signal() }
        completion.wait()
        return authorizationStatus()
    }

    public static let descriptor = DomainDescriptor(
        id: "photos",
        writeLane: "photos",
        capabilityLevels: ["r", "rw"],
        allowDirect: true,
        inspectPermissions: { executionMode, environment in
            let rawStatus: String
            if environment.isLiveEnvironment {
                rawStatus = authorizationStatus().rawValue
            } else if let fixture = environment.fixturePermissionStatus(for: "photos") {
                rawStatus = fixture
            } else {
                return []
            }
            let status = PhotosAccessStatus(rawValue: rawStatus) ?? .restricted
            let settingsTarget = executionMode == .permissionHost ? "Cobblesmith.app" : "the app that launched cobble"
            let manualStep = "Enable Full Access for \(settingsTarget) in "
                + "System Settings > Privacy & Security > Photos."
            let doctorSteps: [String]
            let authorizeSteps: [String]
            switch status {
            case .granted:
                doctorSteps = []
                authorizeSteps = []
            case .notDetermined:
                let command = executionMode == .direct ? "cobble authorize --direct" : "cobble authorize"
                doctorSteps = ["Run \(command) in an interactive terminal to request Photos Read/Write access."]
                authorizeSteps = [manualStep]
            case .limited, .addOnly, .denied, .restricted:
                doctorSteps = [manualStep]
                authorizeSteps = [manualStep]
            }
            return [
                DomainPermissionProbe(
                    key: "photos",
                    status: status.rawValue,
                    isHealthy: status == .granted,
                    doctorRemediations: doctorSteps,
                    manualAuthorizeSteps: authorizeSteps
                )
            ]
        },
        authorizePermissions: { _, environment in
            let rawStatus: String
            if environment.isLiveEnvironment {
                rawStatus = authorizationStatus().rawValue
            } else if let fixture = environment.fixturePermissionStatus(for: "photos") {
                rawStatus = fixture
            } else {
                return []
            }
            let shouldPrompt = rawStatus == PhotosAccessStatus.notDetermined.rawValue
            if shouldPrompt {
                if environment.isLiveEnvironment {
                    _ = requestAccess()
                } else {
                    _ = try environment.requestFixturePermission(for: "photos")
                }
            }
            return [DomainAuthorizeOutcome(promptedKey: "photosPrompted", wasPrompted: shouldPrompt)]
        }
    )

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
    }
}

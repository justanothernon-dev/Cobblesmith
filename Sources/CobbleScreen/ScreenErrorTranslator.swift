import Foundation
import ScreenCaptureKit
import SmithCore

public enum ScreenErrorTranslator {
    static let remediation = "Enable Cobblesmith.app in System Settings > Privacy & Security > "
        + "Screen & System Audio Recording, then run cobble stop-host."
    static let consentRequired = SmithError(
        code: "screen_consent_required", message: "Screen Recording access is required.",
        exitCode: .permissionOrGuardBlocked, missingPermission: "screen_recording",
        remediation: remediation, retrySafe: true
    )
    static let windowNotFound = SmithError(code: "window_not_found", message: "Window not found.", exitCode: .notFound)
    static let captureFailed = SmithError(
        code: "capture_failed", message: "Could not capture the window.", exitCode: .runtimeOrUncertainFailure,
        retrySafe: true
    )

    public static func translate(_ error: any Error) -> SmithError {
        if let error = error as? SmithError { return error }
        let native = error as NSError
        guard native.domain == SCStreamErrorDomain else { return captureFailed }
        switch native.code {
        case -3801: return consentRequired
        case -3803: return SmithError(code: "screen_signing_invalid", message: "Check the Permission Host signature.",
                                      exitCode: .permissionOrGuardBlocked)
        case -3815 ... -3813: return windowNotFound
        case -3817, -3821: return SmithError(code: "capture_interrupted", message: "Window capture was interrupted.",
                                             exitCode: .runtimeOrUncertainFailure, retrySafe: true)
        case -3818: return SmithError(code: "audio_capture_failed", message: "Audio capture failed to start.",
                                      exitCode: .runtimeOrUncertainFailure, retrySafe: true)
        case -3822: return SmithError(code: "insufficient_storage", message: "Available storage is insufficient.",
                                      exitCode: .runtimeOrUncertainFailure)
        case -3823: return SmithError(code: "screen_capture_unsupported", message: "This capture is unsupported.",
                                      exitCode: .runtimeOrUncertainFailure)
        default: return captureFailed
        }
    }
}

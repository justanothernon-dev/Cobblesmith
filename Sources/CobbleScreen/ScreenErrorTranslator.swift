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

    static func ambiguousTarget(_ windows: [ScreenWindowInfo]) -> SmithError {
        let candidates = windows.map { window in
            let source = window.bundleId.map { "\(window.appName) (\($0))" } ?? window.appName
            return SmithCandidate(id: String(window.windowId), title: window.title ?? "(untitled)", source: source)
        }
        return SmithError(
            code: "ambiguous_target",
            message: "\(windows.count) windows match; pass a window ID or narrow with --title.",
            exitCode: .ambiguousTarget,
            hint: "Pass a candidate id as the positional WINDOW_ID or narrow with --title.",
            candidates: candidates
        )
    }
    static let captureFailed = SmithError(
        code: "capture_failed", message: "Could not capture the window.", exitCode: .runtimeOrUncertainFailure,
        retrySafe: true
    )

    static let captureTimedOut = SmithError(
        code: "capture_failed", message: "ScreenCaptureKit did not respond in time.",
        exitCode: .runtimeOrUncertainFailure,
        remediation: "Retry the command, or run cobble stop-host if ScreenCaptureKit remains unresponsive.",
        retrySafe: true
    )

    public static func translate(_ error: any Error) -> SmithError {
        if let error = error as? SmithError { return error }
        let native = error as NSError
        guard native.domain == SCStreamErrorDomain,
              let code = SCStreamError.Code(rawValue: native.code) else { return captureFailed }
        switch code {
        case .userDeclined: return consentRequired
        case .missingEntitlements:
            return SmithError(code: "screen_signing_invalid", message: "Check the Permission Host signature.",
                              exitCode: .permissionOrGuardBlocked)
        case .noWindowList, .noDisplayList, .noCaptureSource: return windowNotFound
        case .userStopped, .systemStoppedStream:
            return SmithError(code: "capture_interrupted", message: "Window capture was interrupted.",
                              exitCode: .runtimeOrUncertainFailure, retrySafe: true)
        case .insufficientStorage:
            return SmithError(code: "insufficient_storage", message: "Available storage is insufficient.",
                              exitCode: .runtimeOrUncertainFailure)
        case .notSupported:
            return SmithError(code: "screen_capture_unsupported", message: "This capture is unsupported.",
                              exitCode: .runtimeOrUncertainFailure)
        default: return captureFailed
        }
    }
}

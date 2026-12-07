import SmithCore
import SmithIdentity
import SmithSQLite

/// Typed errors for Call History and Voicemail commands.
public enum PhoneErrors {
    public static func usageError(_ message: String, hint: String? = nil) -> SmithError {
        SmithError(code: "usage_error", message: message, exitCode: .usageError, hint: hint)
    }

    public static func fullDiskAccessRequired(domain: String, status: TCCGrantState = .denied) -> SmithError {
        SmithError(code: "full_disk_access_required", message: "Full Disk Access is required to read \(domain).",
                   exitCode: .permissionOrGuardBlocked, missingPermission: "full_disk_access", status: status.rawValue,
                   remediation: "Enable Full Disk Access for Cobblesmith.app in "
                       + "System Settings > Privacy & Security > Full Disk Access.")
    }

    public static func callsStoreNotReady() -> SmithError { storeNotReady("calls") }

    public static func voicemailStoreNotReady() -> SmithError { storeNotReady("voicemail") }

    private static func storeNotReady(_ domain: String) -> SmithError {
        SmithError(code: "\(domain)_store_not_ready", message: "The local \(domain) store is unavailable.",
                   exitCode: .runtimeOrUncertainFailure, remediation: "Open Phone.app or FaceTime.app and retry.",
                   retrySafe: true)
    }

    public static func callsStoreBusy() -> SmithError { storeBusy("calls") }

    public static func voicemailStoreBusy() -> SmithError { storeBusy("voicemail") }

    private static func storeBusy(_ domain: String) -> SmithError {
        SmithError(code: "\(domain)_store_busy", message: "The local \(domain) store is busy.",
                   exitCode: .runtimeOrUncertainFailure, retrySafe: true)
    }

    public static func callsSchemaUnsupported(_ detail: String? = nil) -> SmithError {
        schemaUnsupported("calls", detail: detail)
    }

    public static func voicemailSchemaUnsupported(_ detail: String? = nil) -> SmithError {
        schemaUnsupported("voicemail", detail: detail)
    }

    private static func schemaUnsupported(_ domain: String, detail: String?) -> SmithError {
        SmithError(code: "\(domain)_schema_unsupported", message: detail ?? "The \(domain) store schema has changed.",
                   exitCode: .runtimeOrUncertainFailure,
                   remediation: "Update cobble to a release supporting this macOS schema.")
    }

    public static func unsupportedFilter(_ message: String) -> SmithError {
        SmithError(code: "unsupported_filter", message: message, exitCode: .usageError)
    }

    public static func invalidVoicemailID(_ raw: String) -> SmithError {
        SmithError(code: "invalid_voicemail_id", message: "Expected a Voicemail UUID, received '\(raw)'.",
                   exitCode: .usageError)
    }

    public static func callNotFound(_ id: String) -> SmithError {
        SmithError(code: "call_not_found", message: "No Call matched '\(id)'.", exitCode: .notFound)
    }

    public static func voicemailNotFound(_ id: String) -> SmithError {
        SmithError(code: "voicemail_not_found", message: "No Voicemail matched '\(id)'.", exitCode: .notFound)
    }

    public static func transcriptUnavailable(id: String, hasAudio: Bool) -> SmithError {
        SmithError(code: "transcript_unavailable", message: "Voicemail '\(id)' has no transcript.",
                   exitCode: .notFound, hint: hasAudio ? "Run cobble transcribe --voicemail \(id)." : nil)
    }

    public static func transcriptDecodeFailed(id: String) -> SmithError {
        SmithError(code: "transcript_decode_failed", message: "The transcript for Voicemail '\(id)' could not be read.",
                   exitCode: .runtimeOrUncertainFailure)
    }

    public static func ambiguousContact() -> SmithError { ContactQueryMatcher.ambiguousContact() }

    static let callsWALStoreErrors = SmithSQLiteWALStoreErrors(
        fullDiskAccessRequired: { fullDiskAccessRequired(domain: "Call History", status: $0) },
        notReady: { callsStoreNotReady() },
        busy: { callsStoreBusy() }
    )

    static let voicemailWALStoreErrors = SmithSQLiteWALStoreErrors(
        fullDiskAccessRequired: { fullDiskAccessRequired(domain: "Voicemail", status: $0) },
        notReady: { voicemailStoreNotReady() },
        busy: { voicemailStoreBusy() }
    )

    public static func unsupportedMedia(_ message: String) -> SmithError {
        SmithError(code: "unsupported_media", message: message, exitCode: .usageError)
    }

    public static func overwriteRefused() -> SmithError {
        SmithError(code: "overwrite_refused", message: "The output file already exists.", exitCode: .usageError)
    }

    public static func icloudOnly(id: String) -> SmithError {
        SmithError(code: "icloud_only", message: "The audio for Voicemail '\(id)' is unavailable on this Mac.",
                   exitCode: .notFound)
    }

    public static func protectedOutputPath() -> SmithError {
        SmithError(code: "protected_output_path", message: "The output path is protected or crosses a symbolic link.",
                   exitCode: .permissionOrGuardBlocked)
    }

    public static func voicemailAssetTooLarge() -> SmithError {
        SmithError(code: "voicemail_asset_too_large", message: "The Voicemail audio file exceeds 100 MiB.",
                   exitCode: .permissionOrGuardBlocked)
    }

    public static func unsafeVoicemailAsset() -> SmithError {
        SmithError(code: "unsafe_voicemail_asset", message: "The Voicemail asset path could not be opened safely.",
                   exitCode: .runtimeOrUncertainFailure)
    }
}

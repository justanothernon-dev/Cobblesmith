import Foundation
import SmithCore

/// Typed `SmithError` builders for Call History and Voicemail commands.
public enum PhoneErrors {
    public static func usageError(_ message: String, hint: String? = nil) -> SmithError {
        SmithError(code: "unimplemented", message: message)
    }

    public static func fullDiskAccessRequired(domain: String, status: TCCGrantState = .denied) -> SmithError {
        SmithError(code: "unimplemented", message: domain)
    }

    public static func callsStoreNotReady() -> SmithError {
        SmithError(code: "unimplemented", message: "callsStoreNotReady")
    }

    public static func voicemailStoreNotReady() -> SmithError {
        SmithError(code: "unimplemented", message: "voicemailStoreNotReady")
    }

    public static func callsStoreBusy() -> SmithError {
        SmithError(code: "unimplemented", message: "callsStoreBusy")
    }

    public static func voicemailStoreBusy() -> SmithError {
        SmithError(code: "unimplemented", message: "voicemailStoreBusy")
    }

    public static func callsSchemaUnsupported(_ detail: String? = nil) -> SmithError {
        SmithError(code: "unimplemented", message: detail ?? "callsSchemaUnsupported")
    }

    public static func voicemailSchemaUnsupported(_ detail: String? = nil) -> SmithError {
        SmithError(code: "unimplemented", message: detail ?? "voicemailSchemaUnsupported")
    }

    public static func unsupportedFilter(_ message: String) -> SmithError {
        SmithError(code: "unimplemented", message: message)
    }

    public static func invalidVoicemailID(_ raw: String) -> SmithError {
        SmithError(code: "unimplemented", message: raw)
    }

    public static func callNotFound(_ id: String) -> SmithError {
        SmithError(code: "unimplemented", message: id)
    }

    public static func voicemailNotFound(_ id: String) -> SmithError {
        SmithError(code: "unimplemented", message: id)
    }

    public static func transcriptUnavailable(id: String, hasAudio: Bool) -> SmithError {
        SmithError(code: "unimplemented", message: id)
    }

    public static func transcriptDecodeFailed(id: String) -> SmithError {
        SmithError(code: "unimplemented", message: id)
    }

    public static func ambiguousContact() -> SmithError {
        SmithError(code: "unimplemented", message: "ambiguousContact")
    }
}

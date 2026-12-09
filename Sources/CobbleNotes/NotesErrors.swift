import Foundation
import SmithCore

/// Domain-owned error constructors for `CobbleNotes`.
public enum NotesErrors {
    public static func invalidConfig(_ message: String) -> SmithError {
        SmithError(code: "invalid_config", message: message, exitCode: .usageError)
    }

    static var fullDiskAccessRequired: SmithError {
        SmithError(
            code: "full_disk_access_required",
            message: "Full Disk Access is required to read the Apple Notes store.",
            exitCode: .permissionOrGuardBlocked,
            missingPermission: "full_disk_access",
            status: "denied",
            remediation: "Enable Full Disk Access for Cobblesmith.app in "
                + "System Settings > Privacy & Security > Full Disk Access."
        )
    }

    static func storeNotReady(_ message: String) -> SmithError {
        SmithError(
            code: "notes_store_not_ready", message: message, exitCode: .runtimeOrUncertainFailure, retrySafe: true,
            hint: "Open Notes once, or wait for it to finish starting, then retry."
        )
    }

    static func schemaUnsupported(_ detail: String) -> SmithError {
        SmithError(
            code: "notes_schema_unsupported",
            message: "This macOS version's Notes store is not supported: \(detail).",
            exitCode: .runtimeOrUncertainFailure, retrySafe: true
        )
    }

    static func readFailed(_ detail: String) -> SmithError {
        SmithError(
            code: "notes_read_failed", message: "The Notes store could not be read: \(detail)",
            exitCode: .runtimeOrUncertainFailure, retrySafe: true
        )
    }

    /// One answer for a missing record and for a record in an account the caller may not see.
    static func notFound(_ kind: String) -> SmithError {
        SmithError(code: "not_found", message: "No matching \(kind) was found.", exitCode: .notFound)
    }

    static var noteLocked: SmithError {
        SmithError(
            code: "note_locked",
            message: "This Note is a Locked Note; its body and attachments cannot be read.",
            exitCode: .permissionOrGuardBlocked
        )
    }

    static var noteUnreadable: SmithError {
        SmithError(
            code: "note_unreadable", message: "This Note's stored body could not be decoded.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    static var attachmentNotDownloaded: SmithError {
        SmithError(
            code: "attachment_not_downloaded",
            message: "The Note Attachment has no local file on this Mac.",
            exitCode: .permissionOrGuardBlocked,
            hint: "Open the Note in Notes so the attachment downloads from iCloud, then retry."
        )
    }

    static func usage(_ code: String, _ message: String) -> SmithError {
        SmithError(code: code, message: message, exitCode: .usageError)
    }
}

extension NotesErrors {
    static func blocked(_ code: String, _ message: String) -> SmithError {
        SmithError(code: code, message: message, exitCode: .permissionOrGuardBlocked)
    }

    static var folderShared: SmithError {
        blocked("folder_shared", "This Notes Folder is shared.")
    }

    static var richContentUndecodable: SmithError {
        blocked("rich_content_protected", "Native Note content could not be decoded, so it cannot be preserved.")
    }

    static var automationDenied: SmithError {
        blocked("notes_automation_denied", "Allow Cobblesmith to control Notes in Automation settings.")
    }

    static var ambiguous: SmithError {
        SmithError(code: "ambiguous_target", message: "Specify an exact Notes identifier or account.",
                   exitCode: .ambiguousTarget)
    }

    public static func uncertain(_ context: String) -> SmithError {
        SmithError(code: "uncertain_write", message: "Notes write could not be confirmed (\(context)).",
                   exitCode: .runtimeOrUncertainFailure, retrySafe: false,
                   hint: "Inspect the target in Notes before retrying.")
    }
}

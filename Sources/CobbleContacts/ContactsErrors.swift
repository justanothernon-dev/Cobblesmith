import SmithCore
import SmithIdentity

enum ContactsErrors {
    static func permissionRequired(_ status: ContactsAccessStatus) -> SmithError {
        SmithError(
            code: "contacts_permission_required",
            message: "Contacts access is required to use cobble contacts.",
            exitCode: .permissionOrGuardBlocked,
            missingPermission: "contacts",
            status: status.rawValue,
            remediation: "Run cobble authorize in an interactive terminal to grant Contacts access."
        )
    }

    static func notFound(_ id: String) -> SmithError {
        SmithError(code: "contact_not_found", message: "No Contact Card found with id \(id).", exitCode: .notFound)
    }

    static var notesEntitlementRequired: SmithError {
        SmithError(
            code: "unsupported_entitlement",
            message: "Contact notes require Apple's restricted Contacts notes entitlement.",
            exitCode: .permissionOrGuardBlocked
        )
    }

    static func usage(_ message: String) -> SmithError {
        SmithError(code: "usage_error", message: message, exitCode: .usageError)
    }

    static func unverifiedWrite(_ command: String, id: String) -> SmithError {
        SmithError(
            code: "contact_write_unverified",
            message: "Apple Contacts accepted the \(command) request for \(id), but readback could not verify it.",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Inspect the Contact Card in Apple Contacts before retrying.",
            retrySafe: false
        )
    }
}

import GrannyCore

enum ContactsErrors {
    static func permissionRequired(_ status: ContactsAccessStatus) -> GrannyError {
        GrannyError(
            code: "contacts_permission_required",
            message: "Contacts access is required to use granny contacts.",
            exitCode: .permissionOrGuardBlocked,
            missingPermission: "contacts",
            status: status.rawValue,
            remediation: "Run granny authorize in an interactive terminal to grant Contacts access."
        )
    }

    static func notFound(_ id: String) -> GrannyError {
        GrannyError(code: "contact_not_found", message: "No Contact Card found with id \(id).", exitCode: .notFound)
    }

    static var notesEntitlementRequired: GrannyError {
        GrannyError(
            code: "unsupported_entitlement",
            message: "Contact notes require Apple's restricted Contacts notes entitlement.",
            exitCode: .permissionOrGuardBlocked
        )
    }

    static func usage(_ message: String) -> GrannyError {
        GrannyError(code: "usage_error", message: message, exitCode: .usageError)
    }

    static func unverifiedWrite(_ command: String, id: String) -> GrannyError {
        GrannyError(
            code: "contact_write_unverified",
            message: "Apple Contacts accepted the \(command) request for \(id), but readback could not verify it.",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Inspect the Contact Card in Apple Contacts before retrying.",
            retrySafe: false
        )
    }
}

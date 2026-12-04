import SmithCore
import SmithIdentity

struct MailParticipantMatch {
    let handles: [String]
    let nameOrAddressQuery: String?
}

struct MailContacts {
    let resolver: ContactResolver

    func searchParticipant(_ value: String) throws -> MailParticipantMatch {
        if value.contains("@") {
            return MailParticipantMatch(handles: [resolver.normalizeHandle(value)], nameOrAddressQuery: nil)
        }
        do {
            let handles = try resolver.resolveByName(value).emailHandles
            return MailParticipantMatch(handles: handles, nameOrAddressQuery: value)
        } catch let error as SmithError where error.code == "ambiguous_target" {
            // Do not disclose unrelated Contact Card IDs, names, or Handles to a Mail-scoped caller.
            throw SmithError(
                code: "ambiguous_contact",
                message: "Multiple Contact Cards matched that name. Pass an exact email Handle instead.",
                exitCode: .ambiguousTarget
            )
        } catch let error as SmithError where error.code == "contact_not_found"
            || error.code == "contacts_permission_required"
            || error.code == "contacts_access_denied" {
            // Fall back to Apple Mail's stored display names and addresses when no Contact Card matched.
            return MailParticipantMatch(handles: [], nameOrAddressQuery: value)
        }
    }

    func searchHandles(_ value: String) throws -> [String] {
        if value.contains("@") { return [resolver.normalizeHandle(value)] }
        do {
            return try resolver.resolveByName(value).emailHandles
        } catch let error as SmithError where error.code == "ambiguous_target" {
            // Do not disclose unrelated Contact Card IDs, names, or Handles to a Mail-scoped caller.
            throw SmithError(
                code: "ambiguous_contact",
                message: "Multiple Contact Cards matched that name. Pass an exact email Handle instead.",
                exitCode: .ambiguousTarget
            )
        }
    }

    func displayNames(_ handles: Set<String>) throws -> [String: String] {
        var names: [String: String] = [:]
        for match in try resolver.resolveHandles(Array(handles)) {
            names[match.rawHandle] = match.contact?.displayName
        }
        return names
    }
}

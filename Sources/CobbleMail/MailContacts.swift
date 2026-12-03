import SmithCore
import SmithIdentity

struct MailContacts {
    let resolver: ContactResolver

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

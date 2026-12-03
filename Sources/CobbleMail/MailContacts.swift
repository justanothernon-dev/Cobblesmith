import SmithIdentity

struct MailContacts {
    let resolver: ContactResolver

    func searchHandles(_ value: String) throws -> [String] {
        if value.contains("@") { return [resolver.normalizeHandle(value)] }
        return try resolver.resolveByName(value).emailHandles
    }

    func displayNames(_ handles: Set<String>) throws -> [String: String] {
        var names: [String: String] = [:]
        for match in try resolver.resolveHandles(Array(handles)) {
            names[match.rawHandle] = match.contact?.displayName
        }
        return names
    }
}

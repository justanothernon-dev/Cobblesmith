import SmithIdentity

struct MailParticipantMatch {
    let handles: [String]
    let nameOrAddressQuery: String?
}

struct MailContacts {
    private let matcher: ContactQueryMatcher

    init(resolver: ContactResolver) {
        matcher = ContactQueryMatcher(resolver: resolver)
    }

    func searchParticipant(_ value: String) throws -> MailParticipantMatch {
        let match = try matcher.match(value, channel: .email)
        return MailParticipantMatch(handles: match.handleKeys, nameOrAddressQuery: match.fallbackNameOrHandleQuery)
    }

    func searchHandles(_ value: String) throws -> [String] {
        try matcher.match(value, channel: .email, strictNotFound: true).handleKeys
    }

    func displayNames(_ handles: Set<String>) throws -> [String: String] {
        try matcher.displayNames(for: handles)
    }
}

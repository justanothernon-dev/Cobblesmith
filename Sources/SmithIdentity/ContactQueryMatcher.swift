import Foundation
import SmithCore

/// Channel filter used when resolving a name or Handle query against Apple Contacts.
public enum ContactQueryChannel: Sendable, Equatable {
    case email
    case phone
    case phoneOrEmail
}

/// Resolved Handle lookup keys and optional raw-string fallback for a participant filter query.
public struct ContactQueryMatch: Sendable, Equatable {
    public let handleKeys: [String]
    public let fallbackNameOrHandleQuery: String?
    public let matchedDirectHandle: Bool
    public let matchedContactCard: Bool

    public init(
        handleKeys: [String],
        fallbackNameOrHandleQuery: String?,
        matchedDirectHandle: Bool,
        matchedContactCard: Bool = false
    ) {
        self.handleKeys = handleKeys
        self.fallbackNameOrHandleQuery = fallbackNameOrHandleQuery
        self.matchedDirectHandle = matchedDirectHandle
        self.matchedContactCard = matchedContactCard
    }
}

/// Shared Contact Card name-or-Handle matcher with oracle-free `ambiguous_contact` errors.
public struct ContactQueryMatcher: Sendable {
    public let resolver: ContactResolver

    public init(resolver: ContactResolver) {
        self.resolver = resolver
    }

    public func match(
        _ query: String,
        channel: ContactQueryChannel,
        strictNotFound: Bool = false
    ) throws -> ContactQueryMatch {
        let isDirect = channel == .email ? query.contains("@") : HandleKeys.looksLikeHandle(query)
        if isDirect {
            return ContactQueryMatch(handleKeys: HandleKeys.keys(query), fallbackNameOrHandleQuery: nil,
                                     matchedDirectHandle: true, matchedContactCard: false)
        }
        do {
            let card = try resolver.resolveByName(query)
            let phones = channel == .email ? [] : card.phoneHandles.flatMap(HandleKeys.keys)
            let emails = channel == .phone ? [] : card.emailHandles
            let keys = SmithDeduplication.deduplicate(phones + emails, by: \.self)
            return ContactQueryMatch(handleKeys: keys, fallbackNameOrHandleQuery: query,
                                     matchedDirectHandle: false, matchedContactCard: true)
        } catch let error as SmithError where error.code == "ambiguous_target" {
            throw Self.ambiguousContact()
        } catch let error as SmithError where !strictNotFound && [
            "contact_not_found", "contacts_permission_required", "contacts_access_denied"
        ].contains(error.code) {
            return ContactQueryMatch(handleKeys: [], fallbackNameOrHandleQuery: query,
                                     matchedDirectHandle: false, matchedContactCard: false)
        }
    }

    public func displayNames(for handles: Set<String>) throws -> [String: String] {
        var names: [String: String] = [:]
        for match in try resolver.resolveHandles(Array(handles)) {
            names[match.rawHandle] = match.contact?.displayName
        }
        return names
    }

    /// A scoped caller may learn that the name is ambiguous, but may not enumerate the candidates.
    public static func ambiguousContact() -> SmithError {
        SmithError(code: "ambiguous_contact",
                   message: "Multiple Contact Cards matched that name. Pass an exact Handle instead.",
                   exitCode: .ambiguousTarget)
    }
}

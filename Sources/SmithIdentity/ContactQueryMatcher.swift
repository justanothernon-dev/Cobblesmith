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

    public init(
        handleKeys: [String],
        fallbackNameOrHandleQuery: String?,
        matchedDirectHandle: Bool
    ) {
        self.handleKeys = handleKeys
        self.fallbackNameOrHandleQuery = fallbackNameOrHandleQuery
        self.matchedDirectHandle = matchedDirectHandle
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
        throw SmithError(code: "unimplemented", message: "ContactQueryMatcher.match stub")
    }

    public func displayNames(for handles: Set<String>) throws -> [String: String] {
        [:]
    }
}

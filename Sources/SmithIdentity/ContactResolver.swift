import Contacts
import Foundation
import Synchronization

/// Seam abstracting Apple Contacts access for live macOS and deterministic fixture tests.
public protocol ContactStore: Sendable {
    func authorizationStatus() -> ContactsAccessStatus
    func hasNotesEntitlement() -> Bool
    func enumerateAllCards(includeNotes: Bool) throws -> [ContactCard]
    func cards(matchingEmails emails: Set<String>, includeNotes: Bool) throws -> [ContactCard]
    /// Returns an optional token that keeps the observation active while retained.
    func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject?
}

public extension ContactStore {
    func cards(matchingEmails emails: Set<String>, includeNotes: Bool = false) throws -> [ContactCard] {
        let targets = ContactCard.emailLookupKeys(emails)
        guard !targets.isEmpty else { return [] }
        return try enumerateAllCards(includeNotes: includeNotes).filter { $0.matchesEmail(in: targets) }
    }
}

package extension ContactCard {
    static func emailLookupKeys(_ addresses: Set<String>) -> Set<String> {
        ContactHandleNormalizer.emailKeys(addresses)
    }

    func matchesEmail(in emails: Set<String>) -> Bool {
        emailHandles.contains { emails.contains(ContactHandleNormalizer.emailKey($0)) }
    }
}

/// Result of passive Handle-to-Contact Card lookup.
public struct HandleResolution: Codable, Sendable, Equatable {
    public let rawHandle: String
    public let normalizedHandle: String
    public let contact: ContactCard?
    public let contactsAccess: ContactsAccessStatus

    public init(
        rawHandle: String,
        normalizedHandle: String,
        contact: ContactCard?,
        contactsAccess: ContactsAccessStatus
    ) {
        self.rawHandle = rawHandle
        self.normalizedHandle = normalizedHandle
        self.contact = contact
        self.contactsAccess = contactsAccess
    }

    public var displayNameOrHandle: String {
        contact?.displayName ?? rawHandle
    }
}

/// Lazy single-pass Contact Resolution module in SmithCore.
public final class ContactResolver: Sendable {
    private enum Observation {
        case pending
        case registered(AnyObject?)
    }

    private struct State {
        let normalizer: ContactHandleNormalizer
        var catalog: ContactCatalog?
        var observation = Observation.pending
    }

    private let store: any ContactStore
    private let state: Mutex<State>
    private let preferTargetedEmailLookups: Bool
    // Notifications can arrive synchronously while the store is enumerating.
    private let catalogIsStale = Mutex(false)

    public init(
        store: any ContactStore = LiveContactStore(),
        defaultRegion: String = "US",
        preferTargetedEmailLookups: Bool = true
    ) {
        self.store = store
        self.preferTargetedEmailLookups = preferTargetedEmailLookups
        state = Mutex(State(normalizer: ContactHandleNormalizer(defaultRegion: defaultRegion)))
    }

    /// The Contacts country code for regionless phone numbers at live entry points, or `US` when unset.
    public static func defaultRegionCode() -> String {
        let code = CNContactsUserDefaults.shared().countryCode.trimmingCharacters(in: .whitespacesAndNewlines)
        return code.isEmpty ? "US" : code.uppercased()
    }

    public func authorizationStatus() -> ContactsAccessStatus {
        store.authorizationStatus()
    }

    /// Returns all cached labeled Contact Cards from the shared warm catalog.
    public func allCards() throws -> [ContactCard] {
        try state.withLock {
            try requiredCatalog(state: &$0, purpose: "list Contact Cards").cards
        }
    }

    /// Marks the warm Contact Card catalog stale so the next read re-enumerates immediately.
    public func invalidate() {
        catalogIsStale.withLock { $0 = true }
    }

    /// Normalizes a Handle without enumerating Contacts or requiring permission.
    public func normalizeHandle(_ handle: String) -> String {
        state.withLock { $0.normalizer.handle(handle).normalized }
    }

    public func resolveHandle(_ handle: String) throws -> HandleResolution {
        try resolveHandles([handle])[0]
    }

    private static let maxTargetedEmailBatch = 8

    public func resolveHandles(_ handles: [String]) throws -> [HandleResolution] {
        guard !handles.isEmpty else { return [] }
        return try state.withLock { state in
            let status = store.authorizationStatus()
            drainStaleCatalog(state: &state)
            if preferTargetedEmailLookups, status == .granted, state.catalog == nil,
               handles.allSatisfy({ $0.contains("@") }),
               ContactHandleNormalizer.emailKeys(handles).count <= Self.maxTargetedEmailBatch {
                return try resolveEmails(handles, normalizer: state.normalizer)
            }
            let catalog = try catalog(for: status, state: &state)
            return handles.map { handle in
                let indexed = state.normalizer.handle(handle)
                return HandleResolution(
                    rawHandle: handle,
                    normalizedHandle: indexed.normalized,
                    contact: catalog?.contact(for: indexed),
                    contactsAccess: status
                )
            }
        }
    }

    private func resolveEmails(
        _ handles: [String],
        normalizer: ContactHandleNormalizer
    ) throws -> [HandleResolution] {
        let keys = handles.map(ContactHandleNormalizer.emailKey)
        let wanted = ContactHandleNormalizer.emailKeys(keys)
        let cards = try store.cards(matchingEmails: wanted, includeNotes: store.hasNotesEntitlement())
        var byEmail: [String: [ContactCard]] = [:]
        for card in SmithDeduplication.deduplicate(cards) {
            let matching = Set(card.emailHandles.map(ContactHandleNormalizer.emailKey)).intersection(wanted)
            guard !matching.isEmpty else { continue }
            for key in matching {
                byEmail[key, default: []].append(card)
            }
        }
        var normalizedById: [String: ContactCard] = [:]
        return zip(handles, keys).map { raw, key in
            let matches = byEmail[key] ?? []
            let resolved: ContactCard?
            if matches.count == 1, let match = matches.first {
                if let cached = normalizedById[match.id] {
                    resolved = cached
                } else {
                    let normalized = ContactCatalog.normalized(match, normalizer: normalizer).card
                    normalizedById[match.id] = normalized
                    resolved = normalized
                }
            } else {
                resolved = nil
            }
            return HandleResolution(
                rawHandle: raw, normalizedHandle: key, contact: resolved, contactsAccess: .granted
            )
        }
    }

    public func searchByName(_ query: String) throws -> [ContactCard] {
        try state.withLock {
            try requiredCatalog(state: &$0, purpose: "search by name").contacts(named: query)
        }
    }

    private func requiredCatalog(state: inout State, purpose: String) throws -> ContactCatalog {
        let status = store.authorizationStatus()
        guard let catalog = try catalog(for: status, state: &state) else {
            throw SmithError(
                code: "contacts_permission_required",
                message: "Contacts access is required to \(purpose).",
                exitCode: .permissionOrGuardBlocked,
                missingPermission: "contacts",
                status: status.rawValue,
                remediation: "Run cobble authorize in an interactive terminal to grant Contacts access."
            )
        }
        return catalog
    }

    public func resolveByName(_ query: String) throws -> ContactCard {
        let matches = try searchByName(query)
        guard let first = matches.first else {
            throw SmithError(
                code: "contact_not_found",
                message: "No Contact Card matched the name.",
                exitCode: .notFound
            )
        }
        guard matches.count == 1 else {
            let candidates = matches.map {
                SmithCandidate(id: $0.id, displayName: $0.displayName, handles: $0.phoneHandles + $0.emailHandles)
            }
            throw SmithError(
                code: "ambiguous_target",
                message: "Multiple Contact Cards matched the name.",
                exitCode: .ambiguousTarget,
                candidates: candidates
            )
        }
        return first
    }

    private func catalog(for status: ContactsAccessStatus, state: inout State) throws -> ContactCatalog? {
        guard status == .granted else {
            state.catalog = nil
            return nil
        }

        drainStaleCatalog(state: &state)
        if state.catalog == nil {
            let cards = try store.enumerateAllCards(includeNotes: store.hasNotesEntitlement())
            state.catalog = ContactCatalog(cards: cards, normalizer: state.normalizer)
        }
        if case .pending = state.observation {
            // Register after the first enumeration so CNContactStore's initial XPC handshake notification
            // does not mark the freshly built catalog stale before the second command runs.
            state.observation = .registered(store.observeChanges { [weak self] in
                self?.invalidate()
            })
        }
        return state.catalog
    }

    private func drainStaleCatalog(state: inout State) {
        let wasStale = catalogIsStale.withLock { stale in
            let previous = stale
            stale = false
            return previous
        }
        if wasStale {
            state.catalog = nil
        }
    }
}

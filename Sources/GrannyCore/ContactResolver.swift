import Foundation

/// Authorization state for Apple Contacts access without triggering OS prompts.
public enum ContactsAccessStatus: String, Codable, Sendable, Equatable {
    case granted
    case notDetermined = "not_determined"
    case denied
    case restricted
}

/// A saved person or organization record in Apple Contacts carrying display names and Handles.
public struct ContactCard: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let givenName: String
    public let familyName: String
    public let nickname: String
    public let organizationName: String
    public let phoneHandles: [String]
    public let emailHandles: [String]
    public let note: String?

    public init(
        id: String,
        displayName: String,
        givenName: String = "",
        familyName: String = "",
        nickname: String = "",
        organizationName: String = "",
        phoneHandles: [String] = [],
        emailHandles: [String] = [],
        note: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.givenName = givenName
        self.familyName = familyName
        self.nickname = nickname
        self.organizationName = organizationName
        self.phoneHandles = phoneHandles
        self.emailHandles = emailHandles
        self.note = note
    }
}

/// Seam abstracting Apple Contacts access for live macOS and deterministic fixture tests.
public protocol ContactStore: Sendable {
    func authorizationStatus() -> ContactsAccessStatus
    func hasNotesEntitlement() -> Bool
    func enumerateAllCards(includeNotes: Bool) throws -> [ContactCard]
    func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject?
}

/// In-memory fixture ContactStore for deterministic Contact Resolution tests.
public final class FixtureContactStore: ContactStore, @unchecked Sendable {
    private let lock = NSLock()
    private var statusValue: ContactsAccessStatus
    private var notesEntitledValue: Bool
    private var cardsValue: [ContactCard]
    private var observers: [UUID: @Sendable () -> Void] = [:]
    public private(set) var enumerateCallCount = 0
    public private(set) var lastIncludeNotesRequested: Bool?

    public init(
        status: ContactsAccessStatus = .granted,
        hasNotesEntitlement: Bool = false,
        cards: [ContactCard] = []
    ) {
        self.statusValue = status
        self.notesEntitledValue = hasNotesEntitlement
        self.cardsValue = cards
    }

    public func authorizationStatus() -> ContactsAccessStatus {
        lock.lock()
        defer { lock.unlock() }
        return statusValue
    }

    public func hasNotesEntitlement() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return notesEntitledValue
    }

    public func enumerateAllCards(includeNotes: Bool) throws -> [ContactCard] {
        lock.lock()
        defer { lock.unlock() }
        enumerateCallCount += 1
        lastIncludeNotesRequested = includeNotes
        return cardsValue.map { card in
            guard includeNotes else {
                return ContactCard(
                    id: card.id,
                    displayName: card.displayName,
                    givenName: card.givenName,
                    familyName: card.familyName,
                    nickname: card.nickname,
                    organizationName: card.organizationName,
                    phoneHandles: card.phoneHandles,
                    emailHandles: card.emailHandles,
                    note: nil
                )
            }
            return card
        }
    }

    public func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject? {
        let token = ObserverToken()
        lock.lock()
        observers[token.id] = handler
        lock.unlock()
        return token
    }

    public func updateCards(_ newCards: [ContactCard], notify: Bool = true) {
        let handlers: [@Sendable () -> Void]
        lock.lock()
        cardsValue = newCards
        handlers = notify ? Array(observers.values) : []
        lock.unlock()
        for handler in handlers {
            handler()
        }
    }

    private final class ObserverToken {
        let id = UUID()
    }
}

/// Live macOS CNContactStore adapter (implemented in Contact Resolution slice).
public struct LiveContactStore: ContactStore, Sendable {
    public init() {}

    public func authorizationStatus() -> ContactsAccessStatus { .notDetermined }
    public func hasNotesEntitlement() -> Bool { false }
    public func enumerateAllCards(includeNotes: Bool) throws -> [ContactCard] { [] }
    public func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject? { nil }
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

/// Lazy single-pass Contact Resolution module in GrannyCore.
public final class ContactResolver: @unchecked Sendable {
    public init(store: any ContactStore = LiveContactStore(), defaultRegion: String = "US") {}

    public func resolveHandle(_ handle: String) throws -> HandleResolution {
        throw GrannyError(code: "unimplemented", message: "ContactResolver unimplemented")
    }

    public func resolveHandles(_ handles: [String]) throws -> [HandleResolution] {
        throw GrannyError(code: "unimplemented", message: "ContactResolver unimplemented")
    }

    public func searchByName(_ query: String) throws -> [ContactCard] {
        throw GrannyError(code: "unimplemented", message: "ContactResolver unimplemented")
    }

    public func resolveByName(_ query: String) throws -> ContactCard {
        throw GrannyError(code: "unimplemented", message: "ContactResolver unimplemented")
    }
}

import Foundation
@_exported import SmithPrimitives

/// Contact Resolution and phone Handle normalization module.
public enum SmithIdentity {
    public static func canParseSamplePhoneNumber(
        _ rawNumber: String,
        in bundle: Bundle = .main,
        allowModuleFallback: Bool = true
    ) -> String? {
        nil
    }
}

public enum ContactsAccessStatus: String, Codable, Sendable, Equatable {
    case granted
    case notDetermined = "not_determined"
    case denied
    case restricted
}

public struct ContactLabeledPhone: Codable, Sendable, Equatable {
    public let label: String?
    public let value: String
    public let normalized: String

    public init(label: String? = nil, value: String, normalized: String = "") {
        self.label = label
        self.value = value
        self.normalized = normalized
    }
}

public struct ContactLabeledEmail: Codable, Sendable, Equatable {
    public let label: String?
    public let value: String

    public init(label: String? = nil, value: String) {
        self.label = label
        self.value = value
    }
}

public struct ContactCard: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let givenName: String
    public let familyName: String
    public let nickname: String
    public let organizationName: String
    public let phoneHandles: [String]
    public let emailHandles: [String]
    public let labeledPhones: [ContactLabeledPhone]
    public let labeledEmails: [ContactLabeledEmail]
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
        labeledPhones: [ContactLabeledPhone]? = nil,
        labeledEmails: [ContactLabeledEmail]? = nil,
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
        self.labeledPhones = labeledPhones ?? []
        self.labeledEmails = labeledEmails ?? []
        self.note = note
    }
}

public protocol ContactStore: Sendable {
    func authorizationStatus() -> ContactsAccessStatus
    func hasNotesEntitlement() -> Bool
    func enumerateAllCards(includeNotes: Bool) throws -> [ContactCard]
    func cards(matchingEmails emails: Set<String>, includeNotes: Bool) throws -> [ContactCard]
    func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject?
}

public struct LiveContactStore: ContactStore {
    public init() {}
    public func authorizationStatus() -> ContactsAccessStatus { .denied }
    public func hasNotesEntitlement() -> Bool { false }
    public func enumerateAllCards(includeNotes: Bool) throws -> [ContactCard] { [] }
    public func cards(matchingEmails emails: Set<String>, includeNotes: Bool) throws -> [ContactCard] { [] }
    public func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject? { nil }
}

public final class FixtureContactStore: ContactStore, @unchecked Sendable {
    public init(
        status: ContactsAccessStatus = .granted,
        hasNotesEntitlement: Bool = false,
        cards: [ContactCard] = []
    ) {}

    public var enumerateCallCount: Int { 0 }
    public var lastIncludeNotesRequested: Bool? { nil }
    public var targetedEmailLookups: [Set<String>] { [] }
    public func authorizationStatus() -> ContactsAccessStatus { .denied }
    public func hasNotesEntitlement() -> Bool { false }
    public func enumerateAllCards(includeNotes: Bool) throws -> [ContactCard] { [] }
    public func cards(matchingEmails emails: Set<String>, includeNotes: Bool = false) throws -> [ContactCard] { [] }
    public func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject? { nil }
    public func updateCards(_ newCards: [ContactCard], notify: Bool = true) {}
}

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

    public var displayNameOrHandle: String { contact?.displayName ?? rawHandle }
}

public final class ContactResolver: Sendable {
    public init(
        store: any ContactStore = LiveContactStore(),
        defaultRegion: String = "US",
        preferTargetedEmailLookups: Bool = true
    ) {}

    public func authorizationStatus() -> ContactsAccessStatus { .denied }
    public func allCards() throws -> [ContactCard] { [] }
    public func invalidate() {}
    public func normalizeHandle(_ handle: String) -> String { "" }

    public func resolveHandle(_ handle: String) throws -> HandleResolution {
        throw SmithError(code: "unimplemented", message: "Unimplemented")
    }

    public func resolveHandles(_ handles: [String]) throws -> [HandleResolution] {
        throw SmithError(code: "unimplemented", message: "Unimplemented")
    }

    public func searchByName(_ query: String) throws -> [ContactCard] {
        throw SmithError(code: "unimplemented", message: "Unimplemented")
    }

    public func resolveByName(_ query: String) throws -> ContactCard {
        throw SmithError(code: "unimplemented", message: "Unimplemented")
    }
}

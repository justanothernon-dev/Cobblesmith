import Foundation
import SmithCore
import SmithIdentity

/// Single boundary seam abstracting Apple Contacts (`CNContactStore`/`CNSaveRequest`) for production and tests.
public protocol ContactsRepository: Sendable {
    func authorizationStatus() -> ContactsAccessStatus
    func hasNotesEntitlement() -> Bool
    func fetchHandleCards() throws -> [ContactsCompactCard]
    func fetchAllContacts(includeNotes: Bool) throws -> [ContactsFullCard]
    func fetchContact(id: String, includeNotes: Bool) throws -> ContactsFullCard?
    func contactExists(id: String) throws -> Bool
    func createContact(_ card: ContactsFullCard) throws -> String
    func updateContact(_ card: ContactsFullCard) throws
    func updateContact(_ card: ContactsFullCard, replacing previous: ContactsFullCard) throws
    func deleteContact(id: String) throws
}

public extension ContactsRepository {
    func contactExists(id: String) throws -> Bool {
        try fetchContact(id: id, includeNotes: false) != nil
    }

    func fetchHandleCards() throws -> [ContactsCompactCard] {
        try fetchAllContacts(includeNotes: false).map {
            ContactsCompactCard(
                id: $0.id, displayName: $0.displayName, givenName: $0.givenName, familyName: $0.familyName,
                nickname: $0.nickname, organizationName: $0.organizationName, phones: $0.phones, emails: $0.emails
            )
        }
    }

    func updateContact(_ card: ContactsFullCard, replacing previous: ContactsFullCard) throws {
        try updateContact(card)
    }
}

/// Deterministic in-memory `ContactsRepository` for unit and acceptance tests.
public final class FixtureContactsRepository: ContactsRepository, @unchecked Sendable {
    private let lock = NSLock()
    private let statusValue: ContactsAccessStatus
    private let notesEntitledValue: Bool
    private var cardsValue: [ContactsFullCard]
    private var nextID = 1
    private var mutationCountValue = 0

    public init(
        status: ContactsAccessStatus = .granted,
        hasNotesEntitlement: Bool = false,
        cards: [ContactsFullCard] = []
    ) {
        self.statusValue = status
        self.notesEntitledValue = hasNotesEntitlement
        self.cardsValue = cards
    }

    public var mutationCount: Int {
        lock.withLock { mutationCountValue }
    }

    public var allCards: [ContactsFullCard] {
        lock.withLock { cardsValue }
    }

    public func authorizationStatus() -> ContactsAccessStatus {
        statusValue
    }

    public func hasNotesEntitlement() -> Bool {
        notesEntitledValue
    }

    public func fetchAllContacts(includeNotes: Bool) throws -> [ContactsFullCard] {
        lock.withLock {
            let allowNote = includeNotes && notesEntitledValue
            return cardsValue.map { sanitize($0, includeNote: allowNote) }
        }
    }

    public func fetchContact(id: String, includeNotes: Bool) throws -> ContactsFullCard? {
        lock.withLock {
            let allowNote = includeNotes && notesEntitledValue
            return cardsValue.first(where: { $0.id == id }).map { sanitize($0, includeNote: allowNote) }
        }
    }

    public func createContact(_ card: ContactsFullCard) throws -> String {
        lock.withLock {
            while cardsValue.contains(where: { $0.id == "contact-created-\(nextID)" }) {
                nextID += 1
            }
            let identifier = card.id.isEmpty ? "contact-created-\(nextID)" : card.id
            nextID += 1
            var stored = card
            stored.id = identifier
            cardsValue.append(stored)
            mutationCountValue += 1
            return identifier
        }
    }

    public func updateContact(_ card: ContactsFullCard) throws {
        try lock.withLock {
            guard let index = cardsValue.firstIndex(where: { $0.id == card.id }) else {
                throw ContactsErrors.notFound(card.id)
            }
            var saved = card
            if !notesEntitledValue {
                saved.note = cardsValue[index].note
            }
            cardsValue[index] = saved
            mutationCountValue += 1
        }
    }

    public func deleteContact(id: String) throws {
        try lock.withLock {
            guard let index = cardsValue.firstIndex(where: { $0.id == id }) else {
                throw ContactsErrors.notFound(id)
            }
            cardsValue.remove(at: index)
            mutationCountValue += 1
        }
    }

    private func sanitize(_ card: ContactsFullCard, includeNote: Bool) -> ContactsFullCard {
        var visible = card
        if !includeNote {
            visible.note = nil
        }
        return visible
    }
}

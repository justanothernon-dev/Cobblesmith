import Foundation
import GrannyCore

/// Single boundary seam abstracting Apple Contacts (`CNContactStore`/`CNSaveRequest`) for production and tests.
public protocol ContactsRepository: Sendable {
    func authorizationStatus() -> ContactsAccessStatus
    func hasNotesEntitlement() -> Bool
    func fetchAllContacts(includeNotes: Bool) throws -> [ContactsFullCard]
    func fetchContact(id: String, includeNotes: Bool) throws -> ContactsFullCard?
    func createContact(_ card: ContactsFullCard) throws -> String
    func updateContact(_ card: ContactsFullCard) throws
    func deleteContact(id: String) throws
}

/// Deterministic in-memory `ContactsRepository` for unit and acceptance tests.
public final class FixtureContactsRepository: ContactsRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var statusValue: ContactsAccessStatus
    private var notesEntitledValue: Bool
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
        lock.withLock { statusValue }
    }

    public func hasNotesEntitlement() -> Bool {
        lock.withLock { notesEntitledValue }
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
            let identifier = card.id.isEmpty ? "contact-created-\(nextID)" : card.id
            nextID += 1
            let stored = ContactsFullCard(
                id: identifier,
                displayName: card.displayName,
                givenName: card.givenName,
                familyName: card.familyName,
                middleName: card.middleName,
                nickname: card.nickname,
                organizationName: card.organizationName,
                departmentName: card.departmentName,
                jobTitle: card.jobTitle,
                phones: card.phones,
                emails: card.emails,
                addresses: card.addresses,
                urls: card.urls,
                birthday: card.birthday,
                socialProfiles: card.socialProfiles,
                relations: card.relations,
                groups: card.groups,
                note: card.note
            )
            cardsValue.append(stored)
            mutationCountValue += 1
            return identifier
        }
    }

    public func updateContact(_ card: ContactsFullCard) throws {
        try lock.withLock {
            guard let index = cardsValue.firstIndex(where: { $0.id == card.id }) else {
                throw GrannyError(
                    code: "contact_not_found",
                    message: "No Contact Card found with id \(card.id).",
                    exitCode: .notFound
                )
            }
            cardsValue[index] = card
            mutationCountValue += 1
        }
    }

    public func deleteContact(id: String) throws {
        try lock.withLock {
            guard let index = cardsValue.firstIndex(where: { $0.id == id }) else {
                throw GrannyError(
                    code: "contact_not_found",
                    message: "No Contact Card found with id \(id).",
                    exitCode: .notFound
                )
            }
            cardsValue.remove(at: index)
            mutationCountValue += 1
        }
    }

    private func sanitize(_ card: ContactsFullCard, includeNote: Bool) -> ContactsFullCard {
        guard !includeNote, card.note != nil else { return card }
        return ContactsFullCard(
            id: card.id,
            displayName: card.displayName,
            givenName: card.givenName,
            familyName: card.familyName,
            middleName: card.middleName,
            nickname: card.nickname,
            organizationName: card.organizationName,
            departmentName: card.departmentName,
            jobTitle: card.jobTitle,
            phones: card.phones,
            emails: card.emails,
            addresses: card.addresses,
            urls: card.urls,
            birthday: card.birthday,
            socialProfiles: card.socialProfiles,
            relations: card.relations,
            groups: card.groups,
            note: nil
        )
    }
}

/// Live Apple Contacts repository over `CNContactStore` and `CNSaveRequest`.
public struct LiveContactsRepository: ContactsRepository {
    public init() {}

    public func authorizationStatus() -> ContactsAccessStatus {
        LiveContactStore().authorizationStatus()
    }

    public func hasNotesEntitlement() -> Bool {
        LiveContactStore().hasNotesEntitlement()
    }

    public func fetchAllContacts(includeNotes: Bool) throws -> [ContactsFullCard] {
        throw GrannyError(code: "not_implemented", message: "LiveContactsRepository not yet implemented.")
    }

    public func fetchContact(id: String, includeNotes: Bool) throws -> ContactsFullCard? {
        throw GrannyError(code: "not_implemented", message: "LiveContactsRepository not yet implemented.")
    }

    public func createContact(_ card: ContactsFullCard) throws -> String {
        throw GrannyError(code: "not_implemented", message: "LiveContactsRepository not yet implemented.")
    }

    public func updateContact(_ card: ContactsFullCard) throws {
        throw GrannyError(code: "not_implemented", message: "LiveContactsRepository not yet implemented.")
    }

    public func deleteContact(id: String) throws {
        throw GrannyError(code: "not_implemented", message: "LiveContactsRepository not yet implemented.")
    }
}

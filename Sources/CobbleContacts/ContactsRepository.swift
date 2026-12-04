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

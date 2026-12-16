import Foundation
import SmithCore
import SmithIdentity

/// Single boundary seam abstracting Apple Contacts (`CNContactStore`/`CNSaveRequest`) for production and tests.
public protocol ContactsRepository: Sendable {
    func authorizationStatus() -> ContactsAccessStatus
    func hasNotesEntitlement() -> Bool
    func fetchHandleCards() throws -> [ContactsCompactCard]
    func fetchContact(id: String, includeNotes: Bool) throws -> ContactsFullCard?
    func createContact(_ card: ContactsFullCard) throws -> String
    func updateContact(_ card: ContactsFullCard, replacing previous: ContactsFullCard) throws
    func deleteContact(id: String) throws
}

import Foundation
import SmithCore
import SmithIdentity

/// Single boundary seam abstracting Apple Contacts (`CNContactStore`/`CNSaveRequest`) for production and tests.
public protocol ContactsRepository: Sendable {
    func authorizationStatus() -> ContactsAccessStatus
    func hasNotesEntitlement() -> Bool
    func fetchHandleCards() throws -> [ContactsCompactCard]
    /// `includeExtended: false` reads only the compact keys used by `get --view summary`.
    func fetchContact(id: String, includeExtended: Bool, includeNotes: Bool) throws -> ContactsFullCard?
    func createContact(_ card: ContactsFullCard) throws -> String
    func updateContact(_ card: ContactsFullCard, replacing previous: ContactsFullCard) throws
    func deleteContact(id: String) throws
}

import Foundation
import CobbleContacts
import SmithCore
import SmithIdentity

/// Deterministic in-memory `ContactsRepository` for unit and acceptance tests.
package final class FixtureContactsRepository: ContactsRepository, @unchecked Sendable {
    private let lock = NSLock()
    private let statusValue: ContactsAccessStatus
    private let notesEntitledValue: Bool
    private var cardsValue: [ContactsFullCard]
    private var nextID = 1
    private var mutationCountValue = 0

    package init(
        status: ContactsAccessStatus = .granted,
        hasNotesEntitlement: Bool = false,
        cards: [ContactsFullCard] = []
    ) {
        self.statusValue = status
        self.notesEntitledValue = hasNotesEntitlement
        self.cardsValue = cards
    }

    package var mutationCount: Int {
        lock.withLock { mutationCountValue }
    }

    package var allCards: [ContactsFullCard] {
        lock.withLock { cardsValue }
    }

    package func authorizationStatus() -> ContactsAccessStatus {
        statusValue
    }

    package func hasNotesEntitlement() -> Bool {
        notesEntitledValue
    }

    package func fetchAllContacts(includeNotes: Bool) throws -> [ContactsFullCard] {
        lock.withLock {
            let allowNote = includeNotes && notesEntitledValue
            return cardsValue.map { sanitize($0, includeNote: allowNote) }
        }
    }

    package func fetchContact(id: String, includeNotes: Bool) throws -> ContactsFullCard? {
        lock.withLock {
            let allowNote = includeNotes && notesEntitledValue
            return cardsValue.first(where: { $0.id == id }).map { sanitize($0, includeNote: allowNote) }
        }
    }

    package func createContact(_ card: ContactsFullCard) throws -> String {
        lock.withLock {
            while cardsValue.contains(where: { $0.id == "contact-created-\(nextID)" }) {
                nextID += 1
            }
            let identifier = card.id.isEmpty ? "contact-created-\(nextID)" : card.id
            nextID += 1
            let stored = copy(card, id: identifier, note: card.note)
            cardsValue.append(stored)
            mutationCountValue += 1
            return identifier
        }
    }

    package func updateContact(_ card: ContactsFullCard) throws {
        try lock.withLock {
            guard let index = cardsValue.firstIndex(where: { $0.id == card.id }) else {
                throw Self.notFound(card.id)
            }
            let saved = notesEntitledValue ? card : copy(card, id: card.id, note: cardsValue[index].note)
            cardsValue[index] = saved
            mutationCountValue += 1
        }
    }

    package func deleteContact(id: String) throws {
        try lock.withLock {
            guard let index = cardsValue.firstIndex(where: { $0.id == id }) else {
                throw Self.notFound(id)
            }
            cardsValue.remove(at: index)
            mutationCountValue += 1
        }
    }

    private static func notFound(_ id: String) -> SmithError {
        SmithError(code: "contact_not_found", message: "No Contact Card found with id \(id).", exitCode: .notFound)
    }

    private func sanitize(_ card: ContactsFullCard, includeNote: Bool) -> ContactsFullCard {
        includeNote ? card : copy(card, id: card.id, note: nil)
    }

    private func copy(_ card: ContactsFullCard, id: String, note: String?) -> ContactsFullCard {
        ContactsFullCard(
            id: id, displayName: card.displayName, givenName: card.givenName, familyName: card.familyName,
            middleName: card.middleName, nickname: card.nickname, organizationName: card.organizationName,
            departmentName: card.departmentName, jobTitle: card.jobTitle, phones: card.phones, emails: card.emails,
            addresses: card.addresses, urls: card.urls, birthday: card.birthday, socialProfiles: card.socialProfiles,
            relations: card.relations, groups: card.groups, note: note, namePrefix: card.namePrefix,
            nameSuffix: card.nameSuffix, previousFamilyName: card.previousFamilyName
        )
    }
}

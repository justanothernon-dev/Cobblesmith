import Foundation
import SmithCore
import SmithIdentity
@testable import CobbleContacts

/// Deterministic in-memory `ContactsRepository` for unit and acceptance tests.
final class FixtureContactsRepository: ContactsRepository, @unchecked Sendable {
    private let lock = NSLock()
    private let statusValue: ContactsAccessStatus
    private let notesEntitledValue: Bool
    private var cardsValue: [ContactsFullCard]
    private var nextID = 1
    private var mutationCountValue = 0

    init(
        status: ContactsAccessStatus = .granted,
        hasNotesEntitlement: Bool = false,
        cards: [ContactsFullCard] = []
    ) {
        self.statusValue = status
        self.notesEntitledValue = hasNotesEntitlement
        self.cardsValue = cards
    }

    var mutationCount: Int {
        lock.withLock { mutationCountValue }
    }

    var allCards: [ContactsFullCard] {
        lock.withLock { cardsValue }
    }

    func authorizationStatus() -> ContactsAccessStatus {
        statusValue
    }

    func hasNotesEntitlement() -> Bool {
        notesEntitledValue
    }

    func fetchAllContacts(includeNotes: Bool) throws -> [ContactsFullCard] {
        lock.withLock {
            let allowNote = includeNotes && notesEntitledValue
            return cardsValue.map { sanitize($0, includeNote: allowNote) }
        }
    }

    func fetchContact(id: String, includeNotes: Bool) throws -> ContactsFullCard? {
        lock.withLock {
            let allowNote = includeNotes && notesEntitledValue
            return cardsValue.first(where: { $0.id == id }).map { sanitize($0, includeNote: allowNote) }
        }
    }

    func createContact(_ card: ContactsFullCard) throws -> String {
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

    func updateContact(_ card: ContactsFullCard) throws {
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

    func deleteContact(id: String) throws {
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

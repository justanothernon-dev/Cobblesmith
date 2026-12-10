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
    private var extendedReadsValue: [Bool] = []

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

    /// The `includeExtended` argument of every `fetchContact` call, in order.
    var extendedReads: [Bool] {
        lock.withLock { extendedReadsValue }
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

    func fetchHandleCards() throws -> [ContactsCompactCard] {
        lock.withLock {
            cardsValue.map {
                ContactsCompactCard(
                    id: $0.id, displayName: $0.displayName, givenName: $0.givenName, familyName: $0.familyName,
                    nickname: $0.nickname, organizationName: $0.organizationName, phones: $0.phones, emails: $0.emails
                )
            }
        }
    }

    func fetchContact(id: String, includeExtended: Bool, includeNotes: Bool) throws -> ContactsFullCard? {
        lock.withLock {
            extendedReadsValue.append(includeExtended)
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
            stored.displayName = Self.displayName(for: card)
            cardsValue.append(stored)
            mutationCountValue += 1
            return identifier
        }
    }

    func updateContact(_ card: ContactsFullCard, replacing previous: ContactsFullCard) throws {
        try lock.withLock {
            guard let index = cardsValue.firstIndex(where: { $0.id == card.id }) else {
                throw ContactsErrors.notFound(card.id)
            }
            var saved = card
            saved.displayName = Self.displayName(for: card)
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

    /// Derives the display name as Apple Contacts does: full name, then nickname, then organization.
    private static func displayName(for card: ContactsFullCard) -> String {
        let fullName = [card.givenName, card.familyName].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        let names = [fullName, card.nickname, card.organizationName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return names.first { !$0.isEmpty } ?? card.displayName
    }

    private func sanitize(_ card: ContactsFullCard, includeNote: Bool) -> ContactsFullCard {
        var visible = card
        if !includeNote {
            visible.note = nil
        }
        return visible
    }
}

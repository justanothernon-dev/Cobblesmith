import Foundation
import SmithIdentity

private extension ContactCard {
    var withoutNote: ContactCard {
        ContactCard(id: id, displayName: displayName, givenName: givenName, familyName: familyName,
                    nickname: nickname, organizationName: organizationName, phoneHandles: phoneHandles,
                    emailHandles: emailHandles, labeledPhones: labeledPhones, labeledEmails: labeledEmails)
    }
}

/// In-memory fixture ContactStore for deterministic Contact Resolution tests.
package final class FixtureContactStore: ContactStore, @unchecked Sendable {
    private let lock = NSLock()
    private var statusValue: ContactsAccessStatus
    private var notesEntitledValue: Bool
    private var cardsValue: [ContactCard]
    private var observers: [UUID: @Sendable () -> Void] = [:]
    private var emailLookupRequests: [Set<String>] = []
    package var targetedEmailLookups: [Set<String>] {
        lock.withLock { emailLookupRequests }
    }

    package func cards(matchingEmails emails: Set<String>, includeNotes: Bool = false) throws -> [ContactCard] {
        let targets = ContactCard.emailLookupKeys(emails)
        guard !targets.isEmpty else { return [] }
        return lock.withLock {
            emailLookupRequests.append(targets)
            let matches = cardsValue.filter { $0.matchesEmail(in: targets) }
            return includeNotes ? matches : matches.map(\.withoutNote)
        }
    }

    private var enumerationCount = 0
    private var includeNotesRequested: Bool?

    package var enumerateCallCount: Int {
        lock.withLock { enumerationCount }
    }

    package var lastIncludeNotesRequested: Bool? {
        lock.withLock { includeNotesRequested }
    }

    package init(
        status: ContactsAccessStatus = .granted,
        hasNotesEntitlement: Bool = false,
        cards: [ContactCard] = []
    ) {
        self.statusValue = status
        self.notesEntitledValue = hasNotesEntitlement
        self.cardsValue = cards
    }

    package func authorizationStatus() -> ContactsAccessStatus {
        lock.lock()
        defer { lock.unlock() }
        return statusValue
    }

    package func hasNotesEntitlement() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return notesEntitledValue
    }

    package func enumerateAllCards(includeNotes: Bool) throws -> [ContactCard] {
        lock.lock()
        defer { lock.unlock() }
        enumerationCount += 1
        includeNotesRequested = includeNotes
        return includeNotes ? cardsValue : cardsValue.map(\.withoutNote)
    }

    package func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject? {
        let token = ObserverToken(store: self)
        lock.lock()
        observers[token.id] = handler
        lock.unlock()
        return token
    }

    package func updateCards(_ newCards: [ContactCard], notify: Bool = true) {
        let handlers: [@Sendable () -> Void]
        lock.lock()
        cardsValue = newCards
        handlers = notify ? Array(observers.values) : []
        lock.unlock()
        for handler in handlers {
            handler()
        }
    }

    private func removeObserver(_ id: UUID) {
        lock.withLock { _ = observers.removeValue(forKey: id) }
    }

    private final class ObserverToken {
        let id = UUID()
        private weak var store: FixtureContactStore?

        init(store: FixtureContactStore) {
            self.store = store
        }

        deinit {
            store?.removeObserver(id)
        }
    }
}

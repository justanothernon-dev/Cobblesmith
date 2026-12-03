import Contacts
import Foundation
import Security

/// Read-only adapter for Apple Contacts.
public struct LiveContactStore: ContactStore {
    public init() {}

    public func authorizationStatus() -> ContactsAccessStatus {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .restricted, .limited: .restricted
        @unknown default: .restricted
        }
    }

    public func hasNotesEntitlement() -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let entitlement = SecTaskCopyValueForEntitlement(task, "com.apple.developer.contacts.notes" as CFString, nil)
        return entitlement as? Bool == true
    }

    public func enumerateAllCards(includeNotes: Bool) throws -> [ContactCard] {
        try fetchCards(includeNotes: includeNotes, emails: nil)
    }

    public func cards(matchingEmails emails: Set<String>, includeNotes: Bool) throws -> [ContactCard] {
        let targets = ContactHandleNormalizer.emailKeys(emails)
        guard !targets.isEmpty else { return [] }
        return try fetchCards(includeNotes: includeNotes, emails: targets)
    }

    private func fetchCards(includeNotes: Bool, emails: Set<String>?) throws -> [ContactCard] {
        let fetchNotes = includeNotes && hasNotesEntitlement()
        var keys: [any CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactGivenNameKey as NSString,
            CNContactFamilyNameKey as NSString,
            CNContactNicknameKey as NSString,
            CNContactOrganizationNameKey as NSString,
            CNContactPhoneNumbersKey as NSString,
            CNContactEmailAddressesKey as NSString
        ]
        if fetchNotes {
            keys.append(CNContactNoteKey as NSString)
        }

        let store = CNContactStore()
        if let emails {
            var seen: Set<String> = []
            var cards: [ContactCard] = []
            for email in emails {
                let matches = try store.unifiedContacts(
                    matching: CNContact.predicateForContacts(matchingEmailAddress: email),
                    keysToFetch: keys
                )
                for contact in matches where seen.insert(contact.identifier).inserted {
                    cards.append(Self.card(contact, includeNotes: fetchNotes))
                }
            }
            return cards
        }
        let request = CNContactFetchRequest(keysToFetch: keys)
        var cards: [ContactCard] = []
        try store.enumerateContacts(with: request) { contact, _ in
            cards.append(Self.card(contact, includeNotes: fetchNotes))
        }
        return cards
    }

    private static func card(_ contact: CNContact, includeNotes: Bool) -> ContactCard {
        let displayName = CNContactFormatter.string(from: contact, style: .fullName)
        let names = [displayName ?? "", contact.nickname, contact.organizationName]
        return ContactCard(
            id: contact.identifier,
            displayName: names.first { !$0.isEmpty } ?? "",
            givenName: contact.givenName,
            familyName: contact.familyName,
            nickname: contact.nickname,
            organizationName: contact.organizationName,
            labeledPhones: contact.phoneNumbers.map {
                ContactLabeledPhone(label: Self.displayLabel($0.label), value: $0.value.stringValue)
            },
            labeledEmails: contact.emailAddresses.map {
                ContactLabeledEmail(label: Self.displayLabel($0.label), value: $0.value as String)
            },
            note: includeNotes ? contact.note : nil
        )
    }

    package static func displayLabel(_ label: String?) -> String? {
        label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) }
    }

    public func observeChanges(_ handler: @escaping @Sendable () -> Void) -> AnyObject? {
        let observer = NotificationCenter.default.addObserver(
            forName: .CNContactStoreDidChange,
            object: nil,
            queue: nil
        ) { _ in handler() }
        return ChangeObservation(observer: observer)
    }

    private final class ChangeObservation {
        let observer: any NSObjectProtocol

        init(observer: any NSObjectProtocol) {
            self.observer = observer
        }

        deinit {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

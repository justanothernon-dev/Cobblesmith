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

        let request = CNContactFetchRequest(keysToFetch: keys)
        var cards: [ContactCard] = []
        try CNContactStore().enumerateContacts(with: request) { contact, _ in
            let displayName = CNContactFormatter.string(from: contact, style: .fullName)
            let names = [displayName ?? "", contact.nickname, contact.organizationName]
            cards.append(ContactCard(
                id: contact.identifier,
                displayName: names.first { !$0.isEmpty } ?? "",
                givenName: contact.givenName,
                familyName: contact.familyName,
                nickname: contact.nickname,
                organizationName: contact.organizationName,
                phoneHandles: contact.phoneNumbers.map { $0.value.stringValue },
                emailHandles: contact.emailAddresses.map { $0.value as String },
                note: fetchNotes ? contact.note : nil
            ))
        }
        return cards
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

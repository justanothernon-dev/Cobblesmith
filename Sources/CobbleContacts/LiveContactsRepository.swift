import Contacts
import Foundation
import SmithCore
import SmithIdentity

/// Live Apple Contacts repository over `CNContactStore` and `CNSaveRequest`.
public struct LiveContactsRepository: ContactsRepository {
    let contactResolver: ContactResolver

    public init(contactResolver: ContactResolver = ContactResolver()) {
        self.contactResolver = contactResolver
    }

    public func authorizationStatus() -> ContactsAccessStatus {
        contactResolver.authorizationStatus()
    }

    public func hasNotesEntitlement() -> Bool {
        LiveContactStore().hasNotesEntitlement()
    }

    public func fetchHandleCards() throws -> [ContactsCompactCard] {
        try translatingStoreErrors {
            try contactResolver.allCards().map(ContactsCompactCard.init)
        }
    }

    public func fetchContact(id: String, includeExtended: Bool, includeNotes: Bool) throws -> ContactsFullCard? {
        guard includeExtended else {
            // Summary reads fetch only the compact keys and skip the group scan.
            return try withStore(id: id) { store in
                try nativeContact(id: id, keys: LiveContactStore.compactKeys, in: store).map(summaryCard)
            }
        }
        let notes = includeNotes && hasNotesEntitlement()
        return try withStore(id: id) { store in
            let keys = Self.fullKeys(includeNotes: notes)
            guard let contact = try nativeContact(id: id, keys: keys, in: store) else { return nil }
            let memberships = try groupMemberships(in: store)
            let groups = memberships[contact.identifier, default: []].sorted()
            return fullCard(contact, groups: groups, includeNotes: notes)
        }
    }

    public func createContact(_ card: ContactsFullCard) throws -> String {
        let notes = try writableNotes(card.note)
        return try withStore { store in
            let contact = CNMutableContact()
            if card.givenName.isEmpty && card.middleName.isEmpty && card.familyName.isEmpty
                && card.nickname.isEmpty && !card.organizationName.isEmpty {
                contact.contactType = .organization
            }
            contact.middleName = card.middleName
            contact.namePrefix = card.namePrefix ?? ""
            contact.nameSuffix = card.nameSuffix ?? ""
            contact.previousFamilyName = card.previousFamilyName ?? ""
            contact.departmentName = card.departmentName
            try apply(card, to: contact, changedFields: Set(card.changedFields(from: Self.emptyCard)))
            if notes {
                contact.note = card.note ?? ""
            }
            let request = CNSaveRequest()
            request.add(contact, toContainerWithIdentifier: nil)
            try store.execute(request)
            return contact.identifier
        }
    }

    public func updateContact(_ card: ContactsFullCard, replacing previous: ContactsFullCard) throws {
        let notes = card.note != previous.note
        if notes && !hasNotesEntitlement() {
            throw ContactsErrors.notesEntitlementRequired
        }

        try withStore(id: card.id) { store in
            let keys = Self.fullKeys(includeNotes: notes)
            guard let native = try nativeContact(id: card.id, keys: keys, in: store) else {
                throw ContactsErrors.notFound(card.id)
            }
            let current = fullCard(native, groups: [], includeNotes: notes)
            let changed = Set(card.changedFields(from: previous))
            guard changed.isDisjoint(with: current.changedFields(from: previous)) else {
                throw SmithError(
                    code: "contact_changed",
                    message: "A field being updated has changed since the Contact Card was read.",
                    exitCode: .permissionOrGuardBlocked,
                    remediation: "Read the Contact Card again before retrying."
                )
            }
            guard !changed.isEmpty else { return }
            let mutable = try mutableCopy(native)
            try apply(card, to: mutable, changedFields: changed)
            if notes {
                mutable.note = card.note ?? ""
            }
            let request = CNSaveRequest()
            request.update(mutable)
            try store.execute(request)
        }
    }

    public func deleteContact(id: String) throws {
        try withStore(id: id) { store in
            let contact: CNContact = try store.unifiedContact(
                withIdentifier: id, keysToFetch: [CNContactIdentifierKey as NSString]
            )
            let request = CNSaveRequest()
            request.delete(try mutableCopy(contact))
            try store.execute(request)
        }
    }

    private func groupMemberships(in store: CNContactStore) throws -> [String: Set<String>] {
        // Contacts exposes membership through group predicates. Fetch only identifiers for this index.
        var memberships: [String: Set<String>] = [:]
        for group in try store.groups(matching: nil) {
            let members = try store.unifiedContacts(
                matching: CNContact.predicateForContactsInGroup(withIdentifier: group.identifier),
                keysToFetch: [CNContactIdentifierKey as NSString]
            )
            for member in members {
                memberships[member.identifier, default: []].insert(group.name)
            }
        }
        return memberships
    }

    private func nativeContact(id: String, keys: [any CNKeyDescriptor], in store: CNContactStore) throws -> CNContact? {
        do {
            return try store.unifiedContact(withIdentifier: id, keysToFetch: keys)
        } catch let error as CNError where Self.isMissing(error.code) {
            return nil
        }
    }

    private func writableNotes(_ note: String?) throws -> Bool {
        guard note != nil else { return false }
        guard hasNotesEntitlement() else { throw ContactsErrors.notesEntitlementRequired }
        return true
    }

    private func mutableCopy(_ contact: CNContact) throws -> CNMutableContact {
        guard let mutable = contact.mutableCopy() as? CNMutableContact else {
            throw Self.storeError
        }
        return mutable
    }

    // `ContactsService` gates every call on permission; a denial raised mid-call is translated below.
    private func withStore<Value>(id: String? = nil, _ operation: (CNContactStore) throws -> Value) throws -> Value {
        try translatingStoreErrors(id: id) { try operation(CNContactStore()) }
    }

    private func translatingStoreErrors<Value>(id: String? = nil, _ operation: () throws -> Value) throws -> Value {
        do {
            return try operation()
        } catch let error as CNError {
            if Self.isMissing(error.code), let id {
                throw ContactsErrors.notFound(id)
            }
            switch error.code {
            case .authorizationDenied:
                throw ContactsErrors.permissionRequired(authorizationStatus())
            case .unauthorizedKeys:
                throw ContactsErrors.notesEntitlementRequired
            case .recordNotWritable, .parentContainerNotWritable, .noAccessableWritableContainers:
                throw SmithError(
                    code: "contact_not_writable",
                    message: "Apple Contacts has no writable location for this change.",
                    exitCode: .permissionOrGuardBlocked
                )
            case .validationMultipleErrors, .validationTypeMismatch, .validationConfigurationError:
                throw Self.validationFailure(error)
            default:
                throw Self.storeError
            }
        } catch let error as SmithError {
            throw error
        } catch {
            throw Self.storeError
        }
    }

    /// Contact Card fields a validation error may name; any other key path is left out of the message.
    private static let reportableKeyPaths: Set<String> = [
        CNContactGivenNameKey, CNContactFamilyNameKey, CNContactMiddleNameKey, CNContactNicknameKey,
        CNContactOrganizationNameKey, CNContactDepartmentNameKey, CNContactJobTitleKey, CNContactBirthdayKey,
        CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactUrlAddressesKey,
        CNContactPostalAddressesKey, CNContactNoteKey
    ]

    /// Names the failing fields from the top-level and nested validation errors, never their values.
    static func validationFailure(_ error: CNError) -> SmithError {
        let children = error.userInfo[CNErrorUserInfoValidationErrorsKey] as? [NSError] ?? []
        let keyPaths = (error.userInfo[CNErrorUserInfoKeyPathsKey] as? [String] ?? [])
            + children.flatMap { $0.userInfo[CNErrorUserInfoKeyPathsKey] as? [String] ?? [] }
        let fields = Set(keyPaths).intersection(reportableKeyPaths).sorted()
        let message = "Apple Contacts rejected one or more Contact Card values"
        return ContactsErrors.usage(fields.isEmpty ? "\(message)." : "\(message): \(fields.joined(separator: ", ")).")
    }

    private static func isMissing(_ code: CNError.Code) -> Bool {
        code == .recordDoesNotExist || code == .recordIdentifierInvalid
    }

    private static var storeError: SmithError {
        SmithError(
            code: "contacts_store_failed",
            message: "Apple Contacts could not complete the request.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    private static var emptyCard: ContactsFullCard {
        ContactsFullCard(id: "", displayName: "")
    }
}

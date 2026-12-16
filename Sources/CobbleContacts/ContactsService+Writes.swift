import Foundation
import SmithCore

extension ContactsService {
    public func create(_ request: ContactsCreateRequest) throws -> SmithPage<ContactsOutcomeExtras, ContactsFullCard> {
        try requirePermission()
        guard Self.hasIdentity(
            givenName: request.givenName, familyName: request.familyName,
            nickname: request.nickname, organizationName: request.organizationName
        ) else {
            throw ContactsErrors.usage("Set a given name, family name, nickname, or organization.")
        }

        // The repository derives the display name, as Apple Contacts does.
        let card = ContactsFullCard(
            id: "", displayName: "", givenName: request.givenName ?? "", familyName: request.familyName ?? "",
            nickname: request.nickname ?? "", organizationName: request.organizationName ?? "",
            jobTitle: request.jobTitle ?? "",
            phones: try newPhones(request.phones), emails: try newEmails(request.emails),
            addresses: request.addresses, urls: request.urls,
            birthday: try ContactsBirthday.validated(request.birthday)
        )
        if !request.allowDuplicate {
            try checkDuplicates(for: card)
        }
        let id = try repository.createContact(card)
        invalidateAfterWrite()
        return output(try readback("create", id: id))
    }

    public func update(
        _ request: ContactsUpdateRequest
    ) throws -> SmithPage<ContactsOutcomeExtras, ContactsUpdateReceipt> {
        try requirePermission()
        try request.validate()
        let before = try existingCard(id: request.id)

        let expected = try applying(request, to: before)
        guard Self.hasIdentity(
            givenName: expected.givenName, familyName: expected.familyName,
            nickname: expected.nickname, organizationName: expected.organizationName
        ) else {
            throw ContactsErrors.usage("Keep a given name, family name, nickname, or organization on the Contact Card.")
        }
        guard !expected.changedFields(from: before).isEmpty else {
            // Supplied values already match: nothing to save, read back, or invalidate.
            return output(ContactsUpdateReceipt(id: before.id, changedFields: [], before: before, after: before))
        }
        try repository.updateContact(expected, replacing: before)
        invalidateAfterWrite()
        let after = try readback("update", id: before.id)
        return output(ContactsUpdateReceipt(
            id: before.id, changedFields: after.changedFields(from: before).map(\.rawValue),
            before: before, after: after
        ))
    }

    public func delete(id: String) throws -> SmithPage<ContactsOutcomeExtras, ContactsDeleteReceipt> {
        try requirePermission()
        let card = try existingCard(id: id)
        try repository.deleteContact(id: card.id)
        invalidateAfterWrite()
        return output(ContactsDeleteReceipt(id: card.id, displayName: card.displayName, deleted: true, card: card))
    }

    private static func hasIdentity(
        givenName: String?,
        familyName: String?,
        nickname: String?,
        organizationName: String?
    ) -> Bool {
        [givenName, familyName, nickname, organizationName].contains {
            !($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func applying(_ request: ContactsUpdateRequest, to before: ContactsFullCard) throws -> ContactsFullCard {
        var card = before
        let cleared = Set(request.clear)
        card.givenName = cleared.contains(.givenName) ? "" : (request.givenName ?? before.givenName)
        card.familyName = cleared.contains(.familyName) ? "" : (request.familyName ?? before.familyName)
        card.nickname = cleared.contains(.nickname) ? "" : (request.nickname ?? before.nickname)
        card.organizationName = cleared.contains(.organization)
            ? "" : (request.organizationName ?? before.organizationName)
        card.jobTitle = cleared.contains(.jobTitle) ? "" : (request.jobTitle ?? before.jobTitle)
        if cleared.contains(.birthday) {
            card.birthday = nil
        } else if let birthday = request.birthday {
            card.birthday = try ContactsBirthday.validated(birthday)
        }

        let phoneRemovals = try ContactsValueRemovals(request.removePhones, normalize: normalize)
        card.phones = try before.phones.filter {
            !phoneRemovals.contains(value: $0.normalized, label: $0.label, rawValue: $0.value)
        } + newPhones(request.addPhones)

        let emailRemovals = try ContactsValueRemovals(request.removeEmails, normalize: Self.normalizeEmail)
        card.emails = try before.emails.filter {
            !emailRemovals.contains(value: Self.normalizeEmail($0.value), label: $0.label)
        } + newEmails(request.addEmails)

        let urlRemovals = try ContactsValueRemovals(request.removeURLs, allowingURL: true)
        card.urls = before.urls.filter { !urlRemovals.contains(value: $0.value, label: $0.label) } + request.addURLs

        let removals = try request.removeAddresses.map(ContactsPostalAddress.parse)
        card.addresses = before.addresses.filter { address in
            !removals.contains { $0.matches(address) }
        } + request.addAddresses
        return card
    }

    private func readback(_ command: String, id: String) throws -> ContactsFullCard {
        do {
            return try existingCard(id: id)
        } catch {
            throw ContactsErrors.unverifiedWrite(command, id: id)
        }
    }

    private func newPhones(_ values: [ContactsLabeledValue]) throws -> [ContactsLabeledPhone] {
        try values.map {
            let value = normalize($0.value)
            guard !value.isEmpty else { throw ContactsErrors.usage("Phone values must be nonempty.") }
            return ContactsLabeledPhone(label: $0.label, value: value, normalized: value)
        }
    }

    private func newEmails(_ values: [ContactsLabeledValue]) throws -> [ContactsLabeledValue] {
        try values.map {
            let value = Self.normalizeEmail($0.value)
            guard !value.isEmpty else { throw ContactsErrors.usage("Email values must be nonempty.") }
            return ContactsLabeledValue(label: $0.label, value: value)
        }
    }
}

public extension ContactsUpdateRequest {
    /// Validates update flags before Permission Host or Contacts store handoff.
    func validate() throws {
        guard hasMutation else {
            throw ContactsErrors.usage("Supply at least one field to update.")
        }
        let cleared = Set(clear)
        let scalars: [(ContactsClearableField, String?)] = [
            (.givenName, givenName),
            (.familyName, familyName),
            (.nickname, nickname),
            (.organization, organizationName),
            (.jobTitle, jobTitle),
            (.birthday, birthday)
        ]
        for (field, value) in scalars {
            guard let value else { continue }
            if cleared.contains(field) {
                throw ContactsErrors.usage("Cannot both set and --clear \(field.rawValue).")
            }
            if field != .birthday, value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ContactsErrors.usage(
                    "Use --clear \(field.rawValue) instead of an empty --\(field.rawValue) value."
                )
            }
        }
        if let birthday {
            _ = try ContactsBirthday.validated(birthday)
        }
    }
}

private extension ContactsUpdateRequest {
    var hasMutation: Bool {
        [givenName, familyName, nickname, organizationName, jobTitle, birthday].contains { $0 != nil }
            || !clear.isEmpty
            || !addPhones.isEmpty || !removePhones.isEmpty || !addEmails.isEmpty || !removeEmails.isEmpty
            || !addURLs.isEmpty || !removeURLs.isEmpty || !addAddresses.isEmpty || !removeAddresses.isEmpty
    }
}

enum ContactsField: String {
    case givenName, familyName, nickname, organizationName, jobTitle, birthday, phones, emails, urls, addresses
}

extension ContactsFullCard {
    func changedFields(from before: Self) -> [ContactsField] {
        let comparisons: [(ContactsField, Bool)] = [
            (.givenName, givenName != before.givenName),
            (.familyName, familyName != before.familyName),
            (.nickname, nickname != before.nickname),
            (.organizationName, organizationName != before.organizationName),
            (.jobTitle, jobTitle != before.jobTitle),
            (.birthday, birthday != before.birthday),
            (.phones, normalizedPhoneKeys(phones) != normalizedPhoneKeys(before.phones)),
            (.emails, normalizedEmailKeys(emails) != normalizedEmailKeys(before.emails)),
            (.urls, normalizedURLKeys(urls) != normalizedURLKeys(before.urls)),
            (.addresses, addresses.map(\.comparable) != before.addresses.map(\.comparable))
        ]
        return comparisons.compactMap { field, changed in changed ? field : nil }
    }

    // Labels compare case-insensitively: Apple Contacts stores a built-in label such as `WORK` as its native
    // constant and reads it back as `work`.
    private func normalizedPhoneKeys(_ list: [ContactsLabeledPhone]) -> [String] {
        list.map { "\(labelKey($0.label)):\($0.normalized)" }
    }

    private func normalizedEmailKeys(_ list: [ContactsLabeledValue]) -> [String] {
        list.map { "\(labelKey($0.label)):\($0.value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())" }
    }

    private func normalizedURLKeys(_ list: [ContactsLabeledValue]) -> [String] {
        list.map { "\(labelKey($0.label)):\($0.value)" }
    }
}

private func labelKey(_ label: String?) -> String { (label ?? "").lowercased() }

private extension ContactsPostalAddress {
    /// Treats an unset optional sub-field and an empty one alike, and labels case-insensitively.
    var comparable: [String] {
        [labelKey(label), street, city, state, postalCode, country,
         isoCountryCode ?? "", subLocality ?? "", subAdministrativeArea ?? ""]
    }
}

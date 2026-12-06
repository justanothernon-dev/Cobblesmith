import Foundation
import SmithCore

extension ContactsService {
    public func create(_ request: ContactsCreateRequest) throws -> SmithPage<ContactsOutcomeExtras, ContactsFullCard> {
        try requirePermission()
        try requireNotesEntitlement(for: request.note)
        let given = request.givenName ?? ""
        let family = request.familyName ?? ""
        let nickname = request.nickname ?? ""
        let organization = request.organizationName ?? ""
        let displayName = Self.displayName(names: [given, family], nickname: nickname, organization: organization)
        guard !displayName.isEmpty else {
            throw ContactsErrors.usage("Set a given name, family name, nickname, or organization.")
        }

        let card = ContactsFullCard(
            id: "", displayName: displayName, givenName: given, familyName: family, nickname: nickname,
            organizationName: organization, jobTitle: request.jobTitle ?? "",
            phones: try newPhones(request.phones), emails: try newEmails(request.emails),
            addresses: request.addresses, urls: request.urls,
            birthday: try ContactsBirthday.validated(request.birthday), note: request.note
        )
        if !request.allowDuplicate {
            try checkDuplicates(for: card)
        }
        if request.dryRun {
            return output(card, dryRun: true)
        }
        let id = try repository.createContact(card)
        invalidateAfterWrite()
        let saved = try readback("create", id: id)
        let mismatches = Set(saved.changedFields(from: card))
        if request.suppliedFields.contains(where: mismatches.contains) {
            throw ContactsErrors.unverifiedWrite("create", id: id)
        }
        return output(saved)
    }

    public func update(
        _ request: ContactsUpdateRequest
    ) throws -> SmithPage<ContactsOutcomeExtras, ContactsUpdateReceipt> {
        try requirePermission()
        let before = try existingCard(id: request.id)
        try requireNotesEntitlement(for: request.note)
        guard request.dryRun || request.hasMutation else {
            throw ContactsErrors.usage("Supply at least one field to update.")
        }

        let expected = try applying(request, to: before)
        let requestedFields = expected.changedFields(from: before)
        var after = expected
        if !request.dryRun, !requestedFields.isEmpty {
            try repository.updateContact(expected, replacing: before)
            invalidateAfterWrite()
            after = try readback("update", id: before.id)
            let mismatches = Set(after.changedFields(from: expected))
            if requestedFields.contains(where: { mismatches.contains($0) }) {
                throw ContactsErrors.unverifiedWrite("update", id: before.id)
            }
        }
        let receipt = ContactsUpdateReceipt(
            id: before.id, changedFields: after.changedFields(from: before).map(\.rawValue),
            before: before, after: after
        )
        return output(receipt, dryRun: request.dryRun)
    }

    public func delete(
        id: String, dryRun: Bool = false
    ) throws -> SmithPage<ContactsOutcomeExtras, ContactsDeleteReceipt> {
        try requirePermission()
        let card = try existingCard(id: id)
        if !dryRun {
            try repository.deleteContact(id: card.id)
            invalidateAfterWrite()
            guard (try? repository.contactExists(id: card.id)) == false else {
                throw ContactsErrors.unverifiedWrite("delete", id: card.id)
            }
        }
        let receipt = ContactsDeleteReceipt(
            id: card.id, displayName: card.displayName, deleted: !dryRun
        )
        return output(receipt, dryRun: dryRun)
    }

    private func applying(_ request: ContactsUpdateRequest, to before: ContactsFullCard) throws -> ContactsFullCard {
        var card = before
        card.givenName = request.givenName ?? before.givenName
        card.familyName = request.familyName ?? before.familyName
        card.nickname = request.nickname ?? before.nickname
        card.organizationName = request.organizationName ?? before.organizationName
        card.jobTitle = request.jobTitle ?? before.jobTitle
        card.note = request.note ?? before.note
        if let birthday = request.birthday {
            card.birthday = try ContactsBirthday.validated(birthday)
        }
        let nameChanged = card.givenName != before.givenName || card.familyName != before.familyName
        let hasName = [card.givenName, card.middleName, card.familyName].contains { !$0.isEmpty }
        let fallbackChanged = card.nickname != before.nickname || card.organizationName != before.organizationName
        if nameChanged || (!hasName && fallbackChanged) {
            card.displayName = Self.displayName(
                names: [card.namePrefix ?? "", card.givenName, card.middleName, card.familyName, card.nameSuffix ?? ""],
                nickname: card.nickname, organization: card.organizationName
            )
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

    private func requireNotesEntitlement(for note: String?) throws {
        if note != nil, !repository.hasNotesEntitlement() {
            throw ContactsErrors.notesEntitlementRequired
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

    private static func displayName(names: [String], nickname: String, organization: String) -> String {
        let fullName = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        let names = [fullName, nickname, organization].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return names.first { !$0.isEmpty } ?? ""
    }
}

private extension ContactsCreateRequest {
    /// Fields the caller set, compared on readback. System-derived fields such as the display name are not.
    var suppliedFields: [ContactsField] {
        let supplied: [(ContactsField, Bool)] = [
            (.givenName, givenName != nil), (.familyName, familyName != nil), (.nickname, nickname != nil),
            (.organizationName, organizationName != nil), (.jobTitle, jobTitle != nil),
            (.birthday, birthday != nil), (.phones, !phones.isEmpty), (.emails, !emails.isEmpty),
            (.urls, !urls.isEmpty), (.addresses, !addresses.isEmpty), (.note, note != nil)
        ]
        return supplied.compactMap { field, isSet in isSet ? field : nil }
    }
}

private extension ContactsUpdateRequest {
    var hasMutation: Bool {
        [givenName, familyName, nickname, organizationName, jobTitle, birthday, note].contains { $0 != nil }
            || !addPhones.isEmpty || !removePhones.isEmpty || !addEmails.isEmpty || !removeEmails.isEmpty
            || !addURLs.isEmpty || !removeURLs.isEmpty || !addAddresses.isEmpty || !removeAddresses.isEmpty
    }
}

enum ContactsField: String {
    case givenName, familyName, nickname, organizationName, jobTitle, birthday, phones, emails, urls, addresses, note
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
            (.addresses, addresses.map(\.comparable) != before.addresses.map(\.comparable)),
            (.note, note != before.note)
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

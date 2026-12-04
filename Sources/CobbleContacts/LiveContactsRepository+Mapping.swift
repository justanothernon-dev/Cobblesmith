import Contacts
import Foundation
import SmithCore
import SmithIdentity

extension LiveContactsRepository {
    static var handleKeys: [any CNKeyDescriptor] {
        [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactGivenNameKey as NSString,
            CNContactFamilyNameKey as NSString,
            CNContactNicknameKey as NSString,
            CNContactOrganizationNameKey as NSString,
            CNContactPhoneNumbersKey as NSString,
            CNContactEmailAddressesKey as NSString
        ]
    }

    static func fullKeys(includeNotes: Bool) -> [any CNKeyDescriptor] {
        var keys: [any CNKeyDescriptor] = handleKeys + [
            CNContactMiddleNameKey as NSString,
            CNContactNamePrefixKey as NSString,
            CNContactNameSuffixKey as NSString,
            CNContactPreviousFamilyNameKey as NSString,
            CNContactDepartmentNameKey as NSString,
            CNContactJobTitleKey as NSString,
            CNContactPostalAddressesKey as NSString,
            CNContactUrlAddressesKey as NSString,
            CNContactBirthdayKey as NSString,
            CNContactSocialProfilesKey as NSString,
            CNContactRelationsKey as NSString
        ]
        if includeNotes {
            keys.append(CNContactNoteKey as NSString)
        }
        return keys
    }

    func compactCard(_ contact: CNContact, normalizePhones: Bool = false) -> ContactsCompactCard {
        let names = [
            CNContactFormatter.string(from: contact, style: .fullName) ?? "",
            contact.nickname, contact.organizationName
        ]
        return ContactsCompactCard(
            id: contact.identifier, displayName: names.first { !$0.isEmpty } ?? "",
            givenName: contact.givenName, familyName: contact.familyName, nickname: contact.nickname,
            organizationName: contact.organizationName, phones: contact.phoneNumbers.map {
                phone($0, normalize: normalizePhones)
            },
            emails: contact.emailAddresses.map(Self.scalar)
        )
    }

    func fullCard(_ contact: CNContact, groups: [String], includeNotes: Bool) -> ContactsFullCard {
        let compact = compactCard(contact, normalizePhones: true)
        return ContactsFullCard(
            id: compact.id, displayName: compact.displayName, givenName: compact.givenName,
            familyName: compact.familyName, middleName: contact.middleName, nickname: compact.nickname,
            organizationName: compact.organizationName, departmentName: contact.departmentName,
            jobTitle: contact.jobTitle, phones: compact.phones, emails: compact.emails,
            addresses: contact.postalAddresses.map(Self.address), urls: contact.urlAddresses.map(Self.scalar),
            birthday: contact.birthday.map(ContactsBirthday.format),
            socialProfiles: contact.socialProfiles.map {
                ContactsSocialProfile(
                    label: Self.displayLabel($0.label), service: $0.value.service,
                    username: $0.value.username, url: $0.value.urlString
                )
            },
            relations: contact.contactRelations.map {
                ContactsLabeledValue(label: Self.displayLabel($0.label), value: $0.value.name)
            },
            groups: groups, note: includeNotes ? contact.note : nil,
            namePrefix: contact.namePrefix, nameSuffix: contact.nameSuffix,
            previousFamilyName: contact.previousFamilyName
        )
    }

    func apply(_ card: ContactsFullCard, to contact: CNMutableContact, changedFields: Set<ContactsField>) throws {
        if changedFields.contains(.givenName) { contact.givenName = card.givenName }
        if changedFields.contains(.familyName) { contact.familyName = card.familyName }
        if changedFields.contains(.nickname) { contact.nickname = card.nickname }
        if changedFields.contains(.organizationName) { contact.organizationName = card.organizationName }
        if changedFields.contains(.jobTitle) { contact.jobTitle = card.jobTitle }
        if changedFields.contains(.birthday) { contact.birthday = try ContactsBirthday.components(card.birthday) }

        if changedFields.contains(.phones) {
            contact.phoneNumbers = Self.reusing(
                contact.phoneNumbers, for: card.phones, matching: { phone($0, normalize: true) }, creating: {
                    CNLabeledValue(label: Self.nativeLabel($0.label), value: CNPhoneNumber(stringValue: $0.value))
                }
            )
        }
        if changedFields.contains(.emails) {
            contact.emailAddresses = Self.reusing(
                contact.emailAddresses, for: card.emails, matching: Self.scalar, creating: Self.nativeScalar
            )
        }
        if changedFields.contains(.urls) {
            contact.urlAddresses = Self.reusing(
                contact.urlAddresses, for: card.urls, matching: Self.scalar, creating: Self.nativeScalar
            )
        }
        if changedFields.contains(.addresses) {
            contact.postalAddresses = Self.reusing(
                contact.postalAddresses, for: card.addresses, matching: Self.address, creating: Self.nativeAddress
            )
        }
    }

    private func phone(_ entry: CNLabeledValue<CNPhoneNumber>, normalize: Bool) -> ContactsLabeledPhone {
        let raw = entry.value.stringValue
        return ContactsLabeledPhone(label: Self.displayLabel(entry.label), value: raw,
                                    normalized: normalize ? contactResolver.normalizeHandle(raw) : "")
    }

    private static func scalar(_ entry: CNLabeledValue<NSString>) -> ContactsLabeledValue {
        ContactsLabeledValue(label: displayLabel(entry.label), value: entry.value as String)
    }

    private static func nativeScalar(_ entry: ContactsLabeledValue) -> CNLabeledValue<NSString> {
        CNLabeledValue(label: nativeLabel(entry.label), value: entry.value as NSString)
    }

    private static func address(_ entry: CNLabeledValue<CNPostalAddress>) -> ContactsPostalAddress {
        let value = entry.value
        return ContactsPostalAddress(
            label: displayLabel(entry.label), street: value.street, city: value.city,
            state: value.state, postalCode: value.postalCode, country: value.country,
            isoCountryCode: nonEmpty(value.isoCountryCode), subLocality: nonEmpty(value.subLocality),
            subAdministrativeArea: nonEmpty(value.subAdministrativeArea)
        )
    }

    /// `CNPostalAddress` reports an unset optional sub-field as `""`; the model spells that `nil`.
    private static func nonEmpty(_ value: String) -> String? { value.isEmpty ? nil : value }

    private static func nativeAddress(_ entry: ContactsPostalAddress) -> CNLabeledValue<CNPostalAddress> {
        let value = CNMutablePostalAddress()
        value.street = entry.street
        value.city = entry.city
        value.state = entry.state
        value.postalCode = entry.postalCode
        value.country = entry.country
        value.isoCountryCode = entry.isoCountryCode ?? ""
        value.subLocality = entry.subLocality ?? ""
        value.subAdministrativeArea = entry.subAdministrativeArea ?? ""
        return CNLabeledValue(label: nativeLabel(entry.label), value: value)
    }

    private static func displayLabel(_ label: String?) -> String? {
        LiveContactStore.displayLabel(label)
    }

    private static func nativeLabel(_ label: String?) -> String? {
        guard let label else { return nil }
        let builtIn = [
            "home": CNLabelHome, "work": CNLabelWork, "school": CNLabelSchool, "other": CNLabelOther,
            "mobile": CNLabelPhoneNumberMobile, "main": CNLabelPhoneNumberMain, "iphone": CNLabelPhoneNumberiPhone,
            "home fax": CNLabelPhoneNumberHomeFax, "work fax": CNLabelPhoneNumberWorkFax,
            "other fax": CNLabelPhoneNumberOtherFax, "pager": CNLabelPhoneNumberPager,
            "icloud": CNLabelEmailiCloud, "homepage": CNLabelURLAddressHomePage
        ]
        return builtIn[label.lowercased()] ?? label
    }

    /// Retain native identifiers and extra fields on every untouched entry.
    private static func reusing<Native, Value: Equatable>(
        _ existing: [Native],
        for values: [Value],
        matching project: (Native) -> Value,
        creating create: (Value) -> Native
    ) -> [Native] {
        var unused = existing.map { (native: $0, value: project($0)) }
        return values.map { value in
            guard let index = unused.firstIndex(where: { $0.value == value }) else { return create(value) }
            return unused.remove(at: index).native
        }
    }
}

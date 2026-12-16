import Foundation

// Keep empty values available to the Contacts adapter and use missing keys on the wire.
private func nonEmpty<Value: Collection>(_ value: Value?) -> Value? {
    guard let value, !value.isEmpty else { return nil }
    return value
}

private func nonEmpty(_ value: String?) -> String? {
    guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return value
}

extension ContactsLabeledValue {
    private enum CodingKeys: String, CodingKey {
        case label, value
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encodeIfPresent(nonEmpty(label), forKey: .label)
        try fields.encode(value, forKey: .value)
    }
}

extension ContactsLabeledPhone {
    private enum CodingKeys: String, CodingKey {
        case label, value
    }

    var wireValue: String? {
        nonEmpty(normalized) ?? nonEmpty(value)
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encodeIfPresent(nonEmpty(label), forKey: .label)
        try fields.encodeIfPresent(wireValue, forKey: .value)
    }
}

extension ContactsPostalAddress {
    private enum CodingKeys: String, CodingKey {
        case label, street, city, state, postalCode
        case country, isoCountryCode, subLocality, subAdministrativeArea
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encodeIfPresent(nonEmpty(label), forKey: .label)
        try fields.encodeIfPresent(nonEmpty(street), forKey: .street)
        try fields.encodeIfPresent(nonEmpty(city), forKey: .city)
        try fields.encodeIfPresent(nonEmpty(state), forKey: .state)
        try fields.encodeIfPresent(nonEmpty(postalCode), forKey: .postalCode)
        try fields.encodeIfPresent(nonEmpty(country), forKey: .country)
        try fields.encodeIfPresent(nonEmpty(isoCountryCode), forKey: .isoCountryCode)
        try fields.encodeIfPresent(nonEmpty(subLocality), forKey: .subLocality)
        try fields.encodeIfPresent(nonEmpty(subAdministrativeArea), forKey: .subAdministrativeArea)
    }
}

extension ContactsSocialProfile {
    private enum CodingKeys: String, CodingKey {
        case label, service, username, url
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encodeIfPresent(nonEmpty(label), forKey: .label)
        try fields.encodeIfPresent(nonEmpty(service), forKey: .service)
        try fields.encodeIfPresent(nonEmpty(username), forKey: .username)
        try fields.encodeIfPresent(nonEmpty(url), forKey: .url)
    }
}

extension ContactsCompactCard {
    private enum CodingKeys: String, CodingKey {
        case id, displayName, nickname, organizationName, phones, emails
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(displayName, forKey: .displayName)
        try fields.encodeIfPresent(nonEmpty(nickname), forKey: .nickname)
        try fields.encodeIfPresent(nonEmpty(organizationName), forKey: .organizationName)
        try fields.encodeIfPresent(nonEmpty(phones.filter { $0.wireValue != nil }), forKey: .phones)
        try fields.encodeIfPresent(nonEmpty(emails), forKey: .emails)
    }
}

extension ContactsFullCard {
    private enum CodingKeys: String, CodingKey {
        case id, displayName, givenName, familyName, middleName
        case nickname, organizationName, departmentName, jobTitle, phones
        case emails, addresses, urls, birthday, socialProfiles
        case relations, groups, note, namePrefix, nameSuffix
        case previousFamilyName
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(displayName, forKey: .displayName)
        try fields.encodeIfPresent(nonEmpty(givenName), forKey: .givenName)
        try fields.encodeIfPresent(nonEmpty(familyName), forKey: .familyName)
        try fields.encodeIfPresent(nonEmpty(middleName), forKey: .middleName)
        try fields.encodeIfPresent(nonEmpty(nickname), forKey: .nickname)
        try fields.encodeIfPresent(nonEmpty(organizationName), forKey: .organizationName)
        try fields.encodeIfPresent(nonEmpty(departmentName), forKey: .departmentName)
        try fields.encodeIfPresent(nonEmpty(jobTitle), forKey: .jobTitle)
        try fields.encodeIfPresent(nonEmpty(phones.filter { $0.wireValue != nil }), forKey: .phones)
        try fields.encodeIfPresent(nonEmpty(emails), forKey: .emails)
        try fields.encodeIfPresent(nonEmpty(addresses), forKey: .addresses)
        try fields.encodeIfPresent(nonEmpty(urls), forKey: .urls)
        try fields.encodeIfPresent(nonEmpty(birthday), forKey: .birthday)
        try fields.encodeIfPresent(nonEmpty(socialProfiles), forKey: .socialProfiles)
        try fields.encodeIfPresent(nonEmpty(relations), forKey: .relations)
        try fields.encodeIfPresent(nonEmpty(groups), forKey: .groups)
        try fields.encodeIfPresent(nonEmpty(note), forKey: .note)
        try fields.encodeIfPresent(nonEmpty(namePrefix), forKey: .namePrefix)
        try fields.encodeIfPresent(nonEmpty(nameSuffix), forKey: .nameSuffix)
        try fields.encodeIfPresent(nonEmpty(previousFamilyName), forKey: .previousFamilyName)
    }
}

import Foundation

// Keep empty values available to the Contacts adapter and use missing keys on the wire.
private func nonEmpty<Value: Collection>(_ value: Value?) -> Value? {
    guard let value, !value.isEmpty else { return nil }
    return value
}

extension ContactsLabeledValue {
    private enum CodingKeys: String, CodingKey {
        case label, value
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            label: try fields.decodeIfPresent(String.self, forKey: .label),
            value: try fields.decode(String.self, forKey: .value)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encodeIfPresent(nonEmpty(label), forKey: .label)
        try fields.encode(value, forKey: .value)
    }
}

extension ContactsLabeledPhone {
    private enum CodingKeys: String, CodingKey {
        case label, value, normalized
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            label: try fields.decodeIfPresent(String.self, forKey: .label),
            value: try fields.decodeIfPresent(String.self, forKey: .value) ?? "",
            normalized: try fields.decode(String.self, forKey: .normalized)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encodeIfPresent(nonEmpty(label), forKey: .label)
        try fields.encodeIfPresent(nonEmpty(value), forKey: .value)
        try fields.encode(normalized, forKey: .normalized)
    }
}

extension ContactsPostalAddress {
    private enum CodingKeys: String, CodingKey {
        case label, street, city, state, postalCode
        case country, isoCountryCode, subLocality, subAdministrativeArea
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            label: try fields.decodeIfPresent(String.self, forKey: .label),
            street: try fields.decodeIfPresent(String.self, forKey: .street) ?? "",
            city: try fields.decodeIfPresent(String.self, forKey: .city) ?? "",
            state: try fields.decodeIfPresent(String.self, forKey: .state) ?? "",
            postalCode: try fields.decodeIfPresent(String.self, forKey: .postalCode) ?? "",
            country: try fields.decodeIfPresent(String.self, forKey: .country) ?? "",
            isoCountryCode: try fields.decodeIfPresent(String.self, forKey: .isoCountryCode),
            subLocality: try fields.decodeIfPresent(String.self, forKey: .subLocality),
            subAdministrativeArea: try fields.decodeIfPresent(String.self, forKey: .subAdministrativeArea)
        )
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

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            label: try fields.decodeIfPresent(String.self, forKey: .label),
            service: try fields.decodeIfPresent(String.self, forKey: .service) ?? "",
            username: try fields.decodeIfPresent(String.self, forKey: .username) ?? "",
            url: try fields.decodeIfPresent(String.self, forKey: .url)
        )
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
        case id, displayName, givenName, familyName, nickname
        case organizationName, phones, emails
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try fields.decode(String.self, forKey: .id),
            displayName: try fields.decode(String.self, forKey: .displayName),
            givenName: try fields.decodeIfPresent(String.self, forKey: .givenName) ?? "",
            familyName: try fields.decodeIfPresent(String.self, forKey: .familyName) ?? "",
            nickname: try fields.decodeIfPresent(String.self, forKey: .nickname) ?? "",
            organizationName: try fields.decodeIfPresent(String.self, forKey: .organizationName) ?? "",
            phones: try fields.decodeIfPresent([ContactsLabeledPhone].self, forKey: .phones) ?? [],
            emails: try fields.decodeIfPresent([ContactsLabeledValue].self, forKey: .emails) ?? []
        )
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(displayName, forKey: .displayName)
        try fields.encodeIfPresent(nonEmpty(givenName), forKey: .givenName)
        try fields.encodeIfPresent(nonEmpty(familyName), forKey: .familyName)
        try fields.encodeIfPresent(nonEmpty(nickname), forKey: .nickname)
        try fields.encodeIfPresent(nonEmpty(organizationName), forKey: .organizationName)
        try fields.encodeIfPresent(nonEmpty(phones), forKey: .phones)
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

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try fields.decode(String.self, forKey: .id),
            displayName: try fields.decode(String.self, forKey: .displayName),
            givenName: try fields.decodeIfPresent(String.self, forKey: .givenName) ?? "",
            familyName: try fields.decodeIfPresent(String.self, forKey: .familyName) ?? "",
            middleName: try fields.decodeIfPresent(String.self, forKey: .middleName) ?? "",
            nickname: try fields.decodeIfPresent(String.self, forKey: .nickname) ?? "",
            organizationName: try fields.decodeIfPresent(String.self, forKey: .organizationName) ?? "",
            departmentName: try fields.decodeIfPresent(String.self, forKey: .departmentName) ?? "",
            jobTitle: try fields.decodeIfPresent(String.self, forKey: .jobTitle) ?? "",
            phones: try fields.decodeIfPresent([ContactsLabeledPhone].self, forKey: .phones) ?? [],
            emails: try fields.decodeIfPresent([ContactsLabeledValue].self, forKey: .emails) ?? [],
            addresses: try fields.decodeIfPresent([ContactsPostalAddress].self, forKey: .addresses) ?? [],
            urls: try fields.decodeIfPresent([ContactsLabeledValue].self, forKey: .urls) ?? [],
            birthday: try fields.decodeIfPresent(String.self, forKey: .birthday),
            socialProfiles: try fields.decodeIfPresent([ContactsSocialProfile].self, forKey: .socialProfiles) ?? [],
            relations: try fields.decodeIfPresent([ContactsLabeledValue].self, forKey: .relations) ?? [],
            groups: try fields.decodeIfPresent([String].self, forKey: .groups) ?? [],
            note: try fields.decodeIfPresent(String.self, forKey: .note),
            namePrefix: try fields.decodeIfPresent(String.self, forKey: .namePrefix),
            nameSuffix: try fields.decodeIfPresent(String.self, forKey: .nameSuffix),
            previousFamilyName: try fields.decodeIfPresent(String.self, forKey: .previousFamilyName)
        )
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
        try fields.encodeIfPresent(nonEmpty(phones), forKey: .phones)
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

/// Scalar fields that `cobble contacts update` can clear with `--clear`.
public enum ContactsClearableField: String, CaseIterable, Sendable, Hashable {
    case givenName = "given-name"
    case familyName = "family-name"
    case nickname = "nickname"
    case organization = "organization"
    case jobTitle = "job-title"
    case birthday = "birthday"
}

/// Request payload for `cobble contacts create`.
public struct ContactsCreateRequest: Sendable, Equatable {
    public let givenName: String?
    public let familyName: String?
    public let nickname: String?
    public let organizationName: String?
    public let jobTitle: String?
    public let birthday: String?
    public let phones: [ContactsLabeledValue]
    public let emails: [ContactsLabeledValue]
    public let urls: [ContactsLabeledValue]
    public let addresses: [ContactsPostalAddress]
    public let allowDuplicate: Bool

    public init(
        givenName: String? = nil,
        familyName: String? = nil,
        nickname: String? = nil,
        organizationName: String? = nil,
        jobTitle: String? = nil,
        birthday: String? = nil,
        phones: [ContactsLabeledValue] = [],
        emails: [ContactsLabeledValue] = [],
        urls: [ContactsLabeledValue] = [],
        addresses: [ContactsPostalAddress] = [],
        allowDuplicate: Bool = false
    ) {
        self.givenName = givenName
        self.familyName = familyName
        self.nickname = nickname
        self.organizationName = organizationName
        self.jobTitle = jobTitle
        self.birthday = birthday
        self.phones = phones
        self.emails = emails
        self.urls = urls
        self.addresses = addresses
        self.allowDuplicate = allowDuplicate
    }
}

/// Request payload for `cobble contacts update <id>`.
public struct ContactsUpdateRequest: Sendable, Equatable {
    public let id: String
    public let givenName: String?
    public let familyName: String?
    public let nickname: String?
    public let organizationName: String?
    public let jobTitle: String?
    public let birthday: String?
    public let clear: [ContactsClearableField]
    public let addPhones: [ContactsLabeledValue]
    public let removePhones: [String]
    public let addEmails: [ContactsLabeledValue]
    public let removeEmails: [String]
    public let addURLs: [ContactsLabeledValue]
    public let removeURLs: [String]
    public let addAddresses: [ContactsPostalAddress]
    public let removeAddresses: [String]

    public init(
        id: String,
        givenName: String? = nil,
        familyName: String? = nil,
        nickname: String? = nil,
        organizationName: String? = nil,
        jobTitle: String? = nil,
        birthday: String? = nil,
        clear: [ContactsClearableField] = [],
        addPhones: [ContactsLabeledValue] = [],
        removePhones: [String] = [],
        addEmails: [ContactsLabeledValue] = [],
        removeEmails: [String] = [],
        addURLs: [ContactsLabeledValue] = [],
        removeURLs: [String] = [],
        addAddresses: [ContactsPostalAddress] = [],
        removeAddresses: [String] = []
    ) {
        self.id = id
        self.givenName = givenName
        self.familyName = familyName
        self.nickname = nickname
        self.organizationName = organizationName
        self.jobTitle = jobTitle
        self.birthday = birthday
        self.clear = clear
        self.addPhones = addPhones
        self.removePhones = removePhones
        self.addEmails = addEmails
        self.removeEmails = removeEmails
        self.addURLs = addURLs
        self.removeURLs = removeURLs
        self.addAddresses = addAddresses
        self.removeAddresses = removeAddresses
    }
}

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
    public let note: String?
    public let allowDuplicate: Bool
    public let dryRun: Bool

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
        note: String? = nil,
        allowDuplicate: Bool = false,
        dryRun: Bool = false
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
        self.note = note
        self.allowDuplicate = allowDuplicate
        self.dryRun = dryRun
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
    public let addPhones: [ContactsLabeledValue]
    public let removePhones: [String]
    public let addEmails: [ContactsLabeledValue]
    public let removeEmails: [String]
    public let addURLs: [ContactsLabeledValue]
    public let removeURLs: [String]
    public let addAddresses: [ContactsPostalAddress]
    public let removeAddresses: [String]
    public let note: String?
    public let dryRun: Bool

    public init(
        id: String,
        givenName: String? = nil,
        familyName: String? = nil,
        nickname: String? = nil,
        organizationName: String? = nil,
        jobTitle: String? = nil,
        birthday: String? = nil,
        addPhones: [ContactsLabeledValue] = [],
        removePhones: [String] = [],
        addEmails: [ContactsLabeledValue] = [],
        removeEmails: [String] = [],
        addURLs: [ContactsLabeledValue] = [],
        removeURLs: [String] = [],
        addAddresses: [ContactsPostalAddress] = [],
        removeAddresses: [String] = [],
        note: String? = nil,
        dryRun: Bool = false
    ) {
        self.id = id
        self.givenName = givenName
        self.familyName = familyName
        self.nickname = nickname
        self.organizationName = organizationName
        self.jobTitle = jobTitle
        self.birthday = birthday
        self.addPhones = addPhones
        self.removePhones = removePhones
        self.addEmails = addEmails
        self.removeEmails = removeEmails
        self.addURLs = addURLs
        self.removeURLs = removeURLs
        self.addAddresses = addAddresses
        self.removeAddresses = removeAddresses
        self.note = note
        self.dryRun = dryRun
    }
}

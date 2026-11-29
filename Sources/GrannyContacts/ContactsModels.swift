import Foundation
import GrannyCore

/// Labeled scalar entry (email, URL, or relation) on a Contact Card.
public struct ContactsLabeledValue: Codable, Sendable, Equatable {
    public let label: String?
    public let value: String

    public init(label: String? = nil, value: String) {
        self.label = label
        self.value = value
    }
}

/// Labeled phone entry carrying both raw display text and normalized E.164 value.
public struct ContactsLabeledPhone: Codable, Sendable, Equatable {
    public let label: String?
    public let value: String
    public let normalized: String

    public init(label: String? = nil, value: String, normalized: String) {
        self.label = label
        self.value = value
        self.normalized = normalized
    }
}

/// Labeled postal address on a Contact Card.
public struct ContactsPostalAddress: Codable, Sendable, Equatable {
    public let label: String?
    public let street: String
    public let city: String
    public let state: String
    public let postalCode: String
    public let country: String

    public init(
        label: String? = nil,
        street: String = "",
        city: String = "",
        state: String = "",
        postalCode: String = "",
        country: String = ""
    ) {
        self.label = label
        self.street = street
        self.city = city
        self.state = state
        self.postalCode = postalCode
        self.country = country
    }
}

/// Labeled social profile on a Contact Card.
public struct ContactsSocialProfile: Codable, Sendable, Equatable {
    public let label: String?
    public let service: String
    public let username: String
    public let url: String?

    public init(label: String? = nil, service: String = "", username: String = "", url: String? = nil) {
        self.label = label
        self.service = service
        self.username = username
        self.url = url
    }
}

/// Compact Contact Card returned by `granny contacts find`.
public struct ContactsCompactCard: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let givenName: String
    public let familyName: String
    public let nickname: String
    public let organizationName: String
    public let phones: [ContactsLabeledPhone]
    public let emails: [ContactsLabeledValue]

    public init(
        id: String,
        displayName: String,
        givenName: String = "",
        familyName: String = "",
        nickname: String = "",
        organizationName: String = "",
        phones: [ContactsLabeledPhone] = [],
        emails: [ContactsLabeledValue] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.givenName = givenName
        self.familyName = familyName
        self.nickname = nickname
        self.organizationName = organizationName
        self.phones = phones
        self.emails = emails
    }
}

/// Full Contact Card returned by `granny contacts get <id>` and verified writes.
public struct ContactsFullCard: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let givenName: String
    public let familyName: String
    public let middleName: String
    public let nickname: String
    public let organizationName: String
    public let departmentName: String
    public let jobTitle: String
    public let phones: [ContactsLabeledPhone]
    public let emails: [ContactsLabeledValue]
    public let addresses: [ContactsPostalAddress]
    public let urls: [ContactsLabeledValue]
    public let birthday: String?
    public let socialProfiles: [ContactsSocialProfile]
    public let relations: [ContactsLabeledValue]
    public let groups: [String]
    public let note: String?

    public init(
        id: String,
        displayName: String,
        givenName: String = "",
        familyName: String = "",
        middleName: String = "",
        nickname: String = "",
        organizationName: String = "",
        departmentName: String = "",
        jobTitle: String = "",
        phones: [ContactsLabeledPhone] = [],
        emails: [ContactsLabeledValue] = [],
        addresses: [ContactsPostalAddress] = [],
        urls: [ContactsLabeledValue] = [],
        birthday: String? = nil,
        socialProfiles: [ContactsSocialProfile] = [],
        relations: [ContactsLabeledValue] = [],
        groups: [String] = [],
        note: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.givenName = givenName
        self.familyName = familyName
        self.middleName = middleName
        self.nickname = nickname
        self.organizationName = organizationName
        self.departmentName = departmentName
        self.jobTitle = jobTitle
        self.phones = phones
        self.emails = emails
        self.addresses = addresses
        self.urls = urls
        self.birthday = birthday
        self.socialProfiles = socialProfiles
        self.relations = relations
        self.groups = groups
        self.note = note
    }
}

/// Member card inside a duplicate Handle group.
public struct ContactsDuplicateMember: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String

    public init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

/// Group of Contact Cards sharing one normalized phone or email Handle.
public struct ContactsDuplicateGroup: Codable, Sendable, Equatable {
    public let handle: String
    public let kind: String
    public let contacts: [ContactsDuplicateMember]

    public init(handle: String, kind: String, contacts: [ContactsDuplicateMember]) {
        self.handle = handle
        self.kind = kind
        self.contacts = contacts
    }
}

/// Response metadata emitted by `granny contacts` subcommands.
public struct ContactsMeta: Codable, Sendable, Equatable {
    public let command: String
    public let version: String?
    public let commit: String?
    public let contactsAccess: String?
    public let query: String?
    public let total: Int?
    public let truncated: Bool?
    public let nextCursor: String?
    public let cardsScanned: Int?
    public let warnings: [String]
    public let dryRun: Bool

    public init(
        command: String,
        version: String? = GrannyCore.version,
        commit: String? = GrannyCore.buildCommit,
        contactsAccess: String? = nil,
        query: String? = nil,
        total: Int? = nil,
        truncated: Bool? = nil,
        nextCursor: String? = nil,
        cardsScanned: Int? = nil,
        warnings: [String] = [],
        dryRun: Bool = false
    ) {
        self.command = command
        self.version = version
        self.commit = commit
        self.contactsAccess = contactsAccess
        self.query = query
        self.total = total
        self.truncated = truncated
        self.nextCursor = nextCursor
        self.cardsScanned = cardsScanned
        self.warnings = warnings
        self.dryRun = dryRun
    }
}

/// Options for `granny contacts find`.
public struct ContactsFindOptions: Sendable, Equatable {
    public let limit: Int?
    public let cursor: String?
    public let all: Bool

    public init(limit: Int? = nil, cursor: String? = nil, all: Bool = false) {
        self.limit = limit
        self.cursor = cursor
        self.all = all
    }
}

/// Output envelope for Contacts read commands.
public struct ContactsReadOutput<Item: Codable & Sendable & Equatable>: Sendable, Equatable {
    public let meta: ContactsMeta
    public let results: [Item]
    public let exitCode: GrannyExitCode

    public init(meta: ContactsMeta, results: [Item], exitCode: GrannyExitCode = .success) {
        self.meta = meta
        self.results = results
        self.exitCode = exitCode
    }
}

/// Request payload for `granny contacts create`.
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

/// Request payload for `granny contacts update <id>`.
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

/// Structured result emitted by `granny contacts update` (before/after diff on dry-run; verified card on commit).
public struct ContactsUpdateReceipt: Codable, Sendable, Equatable {
    public let id: String
    public let dryRun: Bool
    public let changedFields: [String]
    public let before: ContactsFullCard
    public let after: ContactsFullCard

    public init(
        id: String,
        dryRun: Bool = false,
        changedFields: [String],
        before: ContactsFullCard,
        after: ContactsFullCard
    ) {
        self.id = id
        self.dryRun = dryRun
        self.changedFields = changedFields
        self.before = before
        self.after = after
    }
}

/// Structured result emitted by `granny contacts delete`.
public struct ContactsDeleteReceipt: Codable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let dryRun: Bool
    public let deleted: Bool

    public init(id: String, displayName: String, dryRun: Bool = false, deleted: Bool) {
        self.id = id
        self.displayName = displayName
        self.dryRun = dryRun
        self.deleted = deleted
    }
}

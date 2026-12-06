import Foundation
import SmithCore
import SmithIdentity

/// Labeled scalar entry (email, URL, or relation) on a Contact Card.
public struct ContactsLabeledValue: Codable, Sendable, Hashable {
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
    public let isoCountryCode: String?
    public let subLocality: String?
    public let subAdministrativeArea: String?

    public init(
        label: String? = nil,
        street: String = "",
        city: String = "",
        state: String = "",
        postalCode: String = "",
        country: String = "",
        isoCountryCode: String? = nil,
        subLocality: String? = nil,
        subAdministrativeArea: String? = nil
    ) {
        self.label = label
        self.street = street
        self.city = city
        self.state = state
        self.postalCode = postalCode
        self.country = country
        self.isoCountryCode = isoCountryCode
        self.subLocality = subLocality
        self.subAdministrativeArea = subAdministrativeArea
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

/// Compact Contact Card returned by `cobble contacts find`.
public struct ContactsCompactCard: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let givenName: String
    public let familyName: String
    public let nickname: String
    public let organizationName: String
    public internal(set) var phones: [ContactsLabeledPhone]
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

/// Full Contact Card returned by `cobble contacts get <id>` and verified writes.
public struct ContactsFullCard: Codable, Sendable, Equatable, Identifiable {
    public internal(set) var id: String
    public internal(set) var displayName: String
    public internal(set) var givenName: String
    public internal(set) var familyName: String
    public let middleName: String
    public let namePrefix: String?
    public let nameSuffix: String?
    public let previousFamilyName: String?
    public internal(set) var nickname: String
    public internal(set) var organizationName: String
    public let departmentName: String
    public internal(set) var jobTitle: String
    public internal(set) var phones: [ContactsLabeledPhone]
    public internal(set) var emails: [ContactsLabeledValue]
    public internal(set) var addresses: [ContactsPostalAddress]
    public internal(set) var urls: [ContactsLabeledValue]
    public internal(set) var birthday: String?
    public let socialProfiles: [ContactsSocialProfile]
    public let relations: [ContactsLabeledValue]
    public let groups: [String]
    public internal(set) var note: String?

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
        note: String? = nil,
        namePrefix: String? = nil,
        nameSuffix: String? = nil,
        previousFamilyName: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.givenName = givenName
        self.familyName = familyName
        self.middleName = middleName
        self.namePrefix = namePrefix
        self.nameSuffix = nameSuffix
        self.previousFamilyName = previousFamilyName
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

/// Response metadata emitted by `cobble contacts` subcommands.
public struct ContactsMeta: Codable, Sendable, Equatable, SmithJSONModel {
    public static let preservedFalseKeys: Set<String> = ["truncated", "deleted"]
    public static let preservedEmptyArrayKeys: Set<String> = ["changedFields"]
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
        version: String? = SmithCore.version,
        commit: String? = SmithCore.buildCommit,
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

/// Options for `cobble contacts find`.
public struct ContactsFindOptions: Sendable, Equatable {
    public let limit: Int?
    public let cursor: String?
    public let all: Bool
    public let view: OutputView

    public init(limit: Int? = nil, cursor: String? = nil, all: Bool = false, view: OutputView = .summary) {
        self.limit = limit
        self.cursor = cursor
        self.all = all
        self.view = view
    }
}

/// Output envelope for Contacts read commands.
public struct ContactsReadOutput<Item: Codable & Sendable & Equatable>: Sendable, Equatable, SmithRenderablePage {
    public let meta: ContactsMeta
    public let results: [Item]
    public let exitCode: SmithExitCode

    public init(meta: ContactsMeta, results: [Item], exitCode: SmithExitCode = .success) {
        self.meta = meta
        self.results = results
        self.exitCode = exitCode
    }

    public func renderOutcomePage() throws -> PermissionHostOneShotResult {
        let json = try SmithJSON.encodeToString(SmithEnvelope(meta: meta, results: results))
        return PermissionHostOneShotResult(exitCode: exitCode.rawValue, stdout: Data((json + "\n").utf8))
    }
}

/// Structured result emitted by `cobble contacts update` (before/after diff on dry-run; verified card on commit).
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

/// Structured result emitted by `cobble contacts delete`.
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

extension ContactsCompactCard {
    init(_ card: ContactCard) {
        self.init(
            id: card.id, displayName: card.displayName, givenName: card.givenName, familyName: card.familyName,
            nickname: card.nickname, organizationName: card.organizationName,
            phones: card.labeledPhones.map {
                ContactsLabeledPhone(label: $0.label, value: $0.value, normalized: $0.normalized)
            },
            emails: card.labeledEmails.map { ContactsLabeledValue(label: $0.label, value: $0.value) }
        )
    }
}

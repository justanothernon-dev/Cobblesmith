import Foundation
import SmithCore
import SmithIdentity

/// Labeled scalar entry (email, URL, or relation) on a Contact Card.
public struct ContactsLabeledValue: Encodable, Sendable, Hashable {
    public let label: String?
    public let value: String

    public init(label: String? = nil, value: String) {
        self.label = label
        self.value = value
    }
}

/// Labeled phone entry carrying both raw display text and normalized E.164 value.
public struct ContactsLabeledPhone: Encodable, Sendable, Equatable {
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
public struct ContactsPostalAddress: Encodable, Sendable, Equatable {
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
public struct ContactsSocialProfile: Encodable, Sendable, Equatable {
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
public struct ContactsCompactCard: Encodable, Sendable, Equatable, Identifiable {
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

/// Full Contact Card returned by `cobble contacts get <id>` and verified writes.
public struct ContactsFullCard: Encodable, Sendable, Equatable, Identifiable {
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

/// Extra outcome field emitted by `cobble contacts duplicates`.
public struct ContactsOutcomeExtras: SmithDomainOutcomeExtras, Codable {
    public let cardsScanned: Int?

    public init(cardsScanned: Int? = nil) {
        self.cardsScanned = cardsScanned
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

/// Structured result emitted by `cobble contacts update`: the card before the change and its post-save readback.
public struct ContactsUpdateReceipt: Encodable, Sendable, Equatable {
    public let id: String
    public let changedFields: [String]
    public let before: ContactsFullCard
    public let after: ContactsFullCard

    public init(
        id: String,
        changedFields: [String],
        before: ContactsFullCard,
        after: ContactsFullCard
    ) {
        self.id = id
        self.changedFields = changedFields
        self.before = before
        self.after = after
    }
}

/// Structured result emitted by `cobble contacts delete`, carrying the readable card as it was before deletion.
public struct ContactsDeleteReceipt: Encodable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let deleted: Bool
    public let card: ContactsFullCard

    public init(id: String, displayName: String, deleted: Bool, card: ContactsFullCard) {
        self.id = id
        self.displayName = displayName
        self.deleted = deleted
        self.card = card
    }
}

extension ContactsCompactCard {
    func projected(view: OutputView, phones: [ContactsLabeledPhone]) -> Self {
        let full = view == .full
        return Self(
            id: id, displayName: displayName, givenName: full ? givenName : "", familyName: full ? familyName : "",
            nickname: nickname, organizationName: organizationName,
            phones: full ? phones : phones.map(\.withoutRedundantValue), emails: emails
        )
    }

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

extension ContactsFullCard {
    var summary: Self {
        Self(
            id: id, displayName: displayName, nickname: nickname, organizationName: organizationName,
            phones: phones.map(\.withoutRedundantValue), emails: emails
        )
    }
}

private extension ContactsLabeledPhone {
    var withoutRedundantValue: Self {
        value == normalized ? Self(label: label, value: "", normalized: normalized) : self
    }
}

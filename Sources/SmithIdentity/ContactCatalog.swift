import Foundation
import PhoneNumberKit

/// Labeled phone Handle on a cached Contact Card snapshot.
public struct ContactLabeledPhone: Codable, Sendable, Equatable {
    public let label: String?
    public let value: String
    public let normalized: String

    public init(label: String? = nil, value: String, normalized: String = "") {
        self.label = label
        self.value = value
        self.normalized = normalized
    }
}

/// Labeled email Handle on a cached Contact Card snapshot.
public struct ContactLabeledEmail: Codable, Sendable, Equatable {
    public let label: String?
    public let value: String

    public init(label: String? = nil, value: String) {
        self.label = label
        self.value = value
    }
}

/// A saved person or organization record in Apple Contacts carrying display names and Handles.
public struct ContactCard: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let displayName: String
    public let givenName: String
    public let familyName: String
    public let nickname: String
    public let organizationName: String
    public let phoneHandles: [String]
    public let emailHandles: [String]
    public let labeledPhones: [ContactLabeledPhone]
    public let labeledEmails: [ContactLabeledEmail]
    public let note: String?

    public init(
        id: String,
        displayName: String,
        givenName: String = "",
        familyName: String = "",
        nickname: String = "",
        organizationName: String = "",
        phoneHandles: [String] = [],
        emailHandles: [String] = [],
        labeledPhones: [ContactLabeledPhone]? = nil,
        labeledEmails: [ContactLabeledEmail]? = nil,
        note: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.givenName = givenName
        self.familyName = familyName
        self.nickname = nickname
        self.organizationName = organizationName
        let resolvedPhones = labeledPhones ?? phoneHandles.map { ContactLabeledPhone(value: $0) }
        let resolvedEmails = labeledEmails ?? emailHandles.map { ContactLabeledEmail(value: $0) }
        self.labeledPhones = resolvedPhones
        self.labeledEmails = resolvedEmails
        self.phoneHandles = phoneHandles.isEmpty ? resolvedPhones.map(\.value) : phoneHandles
        self.emailHandles = emailHandles.isEmpty ? resolvedEmails.map(\.value) : emailHandles
        self.note = note
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, givenName, familyName, nickname, organizationName
        case phoneHandles, emailHandles, labeledPhones, labeledEmails, note
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let phones = try container.decodeIfPresent([String].self, forKey: .phoneHandles) ?? []
        let emails = try container.decodeIfPresent([String].self, forKey: .emailHandles) ?? []
        self.init(
            id: try container.decode(String.self, forKey: .id),
            displayName: try container.decode(String.self, forKey: .displayName),
            givenName: try container.decodeIfPresent(String.self, forKey: .givenName) ?? "",
            familyName: try container.decodeIfPresent(String.self, forKey: .familyName) ?? "",
            nickname: try container.decodeIfPresent(String.self, forKey: .nickname) ?? "",
            organizationName: try container.decodeIfPresent(String.self, forKey: .organizationName) ?? "",
            phoneHandles: phones,
            emailHandles: emails,
            labeledPhones: try container.decodeIfPresent([ContactLabeledPhone].self, forKey: .labeledPhones),
            labeledEmails: try container.decodeIfPresent([ContactLabeledEmail].self, forKey: .labeledEmails),
            note: try container.decodeIfPresent(String.self, forKey: .note)
        )
    }
}

enum ContactHandleKey: Hashable {
    case email(String)
    case phone(String)
    case phoneSuffix(String)
    case regionlessPhoneSuffix(String)
}

struct IndexedContactHandle {
    let normalized: String
    let exactKey: ContactHandleKey
    var suffix: String?
    var isRegionless = false

    var fallbackKey: ContactHandleKey? {
        suffix.map { isRegionless ? .phoneSuffix($0) : .regionlessPhoneSuffix($0) }
    }

    var indexKeys: [ContactHandleKey] {
        guard let suffix else { return [exactKey] }
        var keys = [exactKey, .phoneSuffix(suffix)]
        if isRegionless {
            keys.append(.regionlessPhoneSuffix(suffix))
        }
        return keys
    }
}

final class ContactHandleNormalizer {
    /// One cached PhoneNumberKit utility per normalizer; its metadata loads on first phone lookup.
    private let loadUtility: () -> PhoneNumberUtility?
    private lazy var utility: PhoneNumberUtility? = loadUtility()
    private let defaultRegion: String

    init(
        defaultRegion: String,
        loadUtility: @escaping () -> PhoneNumberUtility? = { PhoneNumberMetadataLoader.makeUtility() }
    ) {
        self.defaultRegion = defaultRegion
        self.loadUtility = loadUtility
    }

    func handle(_ value: String) -> IndexedContactHandle {
        value.contains("@") ? email(value) : phone(value)
    }

    static func emailKey(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func emailKeys<S: Sequence>(_ values: S) -> Set<String> where S.Element == String {
        Set(values.map(emailKey)).filter { !$0.isEmpty }
    }

    func email(_ value: String) -> IndexedContactHandle {
        let normalized = Self.emailKey(value)
        return IndexedContactHandle(normalized: normalized, exactKey: .email(normalized))
    }

    func phone(_ value: String) -> IndexedContactHandle {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let isRegionless = !raw.hasPrefix("+")
        // PhoneNumberKit needs valid region metadata even for an explicit country code.
        let parsed = utility.flatMap { try? $0.parse(raw, withRegion: isRegionless ? defaultRegion : "US") }
        let normalized: String
        if let utility, let parsed {
            normalized = utility.format(parsed, toType: .e164)
        } else {
            normalized = raw
        }
        let digits = normalized.unicodeScalars.compactMap { scalar in
            CharacterSet.decimalDigits.contains(scalar) ? Character(String(scalar)).wholeNumberValue : nil
        }.map(String.init).joined()
        let isForeign = isForeignNumber(parsed: parsed, normalized: normalized, digits: digits)
        let suffix = digits.count >= 10 && !isForeign ? String(digits.suffix(10)) : nil
        return IndexedContactHandle(
            normalized: normalized,
            exactKey: .phone(normalized),
            suffix: suffix,
            isRegionless: isRegionless
        )
    }

    /// A number whose country code differs from the default region's matches only on its exact E.164 key,
    /// so a foreign Handle and a domestic Contact Card sharing their trailing 10 digits never collide.
    private func isForeignNumber(parsed: PhoneNumber?, normalized: String, digits: String) -> Bool {
        guard let utility else {
            return normalized.hasPrefix("+")
        }
        guard let homeCode = utility.countryCode(for: defaultRegion) else { return false }
        if let parsed {
            return parsed.countryCode != homeCode
        }
        let homePrefix = String(homeCode)
        if normalized.hasPrefix("+") {
            return !digits.hasPrefix(homePrefix)
        }
        if let idd = utility.metadata(for: defaultRegion)?.internationalPrefix,
           !idd.isEmpty,
           let match = try? Regex("^(?:\(idd))").prefixMatch(in: digits) {
            let afterIDD = digits[match.range.upperBound...]
            return !afterIDD.isEmpty && !afterIDD.hasPrefix(homePrefix)
        }
        return false
    }
}

struct ContactCatalog {
    struct NormalizedCard {
        let card: ContactCard
        let handles: [IndexedContactHandle]
    }

    private(set) var cards: [ContactCard] = []
    private var byName: [String: [ContactCard]] = [:]
    private var byHandle: [ContactHandleKey: [ContactCard]] = [:]

    static func normalized(_ card: ContactCard, normalizer: ContactHandleNormalizer) -> NormalizedCard {
        let phones = card.labeledPhones.map { normalizer.phone($0.value) }
        let emails = card.labeledEmails.map { normalizer.email($0.value) }
        let normalized = ContactCard(
            id: card.id,
            displayName: card.displayName,
            givenName: card.givenName,
            familyName: card.familyName,
            nickname: card.nickname,
            organizationName: card.organizationName,
            phoneHandles: phones.map(\.normalized),
            emailHandles: emails.map(\.normalized),
            labeledPhones: zip(card.labeledPhones, phones).map { phone, indexed in
                ContactLabeledPhone(label: phone.label, value: phone.value, normalized: indexed.normalized)
            },
            labeledEmails: card.labeledEmails,
            note: card.note
        )
        return NormalizedCard(card: normalized, handles: phones + emails)
    }

    init(cards: [ContactCard], normalizer: ContactHandleNormalizer) {
        for card in SmithDeduplication.deduplicate(cards) {
            let entry = Self.normalized(card, normalizer: normalizer)
            self.cards.append(entry.card)
            let keys = Set(entry.handles.filter { !$0.normalized.isEmpty }.flatMap(\.indexKeys))
            for key in keys {
                byHandle[key, default: []].append(entry.card)
            }
            let names = [
                card.displayName, card.givenName, card.familyName,
                [card.givenName, card.familyName].joined(separator: " "), card.nickname, card.organizationName
            ]
            let tokens = names.flatMap { $0.components(separatedBy: CharacterSet.alphanumerics.inverted) }
            for key in Set((names + tokens).map(Self.nameKey)) where !key.isEmpty {
                byName[key, default: []].append(entry.card)
            }
        }
    }

    private static func nameKey(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    func contacts(named query: String) -> [ContactCard] {
        byName[Self.nameKey(query)] ?? []
    }

    func contact(for handle: IndexedContactHandle) -> ContactCard? {
        let matches = byHandle[handle.exactKey] ?? handle.fallbackKey.flatMap { byHandle[$0] } ?? []
        return matches.count == 1 ? matches.first : nil
    }
}

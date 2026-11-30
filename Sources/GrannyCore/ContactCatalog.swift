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
    private lazy var utility = PhoneNumberMetadataLoader.makeUtility()
    private let defaultRegion: String

    init(defaultRegion: String) {
        self.defaultRegion = defaultRegion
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
        if let local = nanpNumber(raw, isRegionless: isRegionless) {
            return local
        }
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
        }
        let suffix = digits.count >= 10 ? digits.suffix(10).map(String.init).joined() : nil
        return IndexedContactHandle(
            normalized: normalized,
            exactKey: .phone(normalized),
            suffix: suffix,
            isRegionless: isRegionless
        )
    }

    private func nanpNumber(_ raw: String, isRegionless: Bool) -> IndexedContactHandle? {
        guard !isRegionless || defaultRegion.uppercased() == "US" else { return nil }
        guard let suffix = Self.extractCleanUSNumber(raw, isRegionless: isRegionless) else { return nil }
        guard let areaCode = Int(suffix.prefix(3)), Self.usAreaCodes.contains(areaCode),
              let exchangeStart = suffix.dropFirst(3).first, exchangeStart >= "2" else { return nil }
        let normalized = "+1" + suffix
        return IndexedContactHandle(normalized: normalized, exactKey: .phone(normalized),
                                    suffix: suffix, isRegionless: isRegionless)
    }

    private static func extractCleanUSNumber(_ raw: String, isRegionless: Bool) -> String? {
        var rest = isRegionless ? raw[...] : raw.dropFirst()
        if !isRegionless {
            guard rest.first == "1" else { return nil }
            rest = rest.dropFirst()
            if let first = rest.first, isSeparator(first) { rest = rest.dropFirst() }
        } else if rest.first == "1", rest.count > 10 {
            rest = rest.dropFirst()
            if let first = rest.first, isSeparator(first) { rest = rest.dropFirst() }
        }
        if rest.count == 10, rest.allSatisfy(\.isASCIIPlainDigit) {
            return String(rest)
        }
        return parseFormattedTenDigits(rest)
    }

    private static func parseFormattedTenDigits(_ text: Substring) -> String? {
        var cursor = text
        let area: Substring
        if cursor.first == "(" {
            cursor = cursor.dropFirst()
            guard cursor.count >= 4 else { return nil }
            area = cursor.prefix(3)
            cursor = cursor.dropFirst(3)
            guard area.allSatisfy(\.isASCIIPlainDigit), cursor.first == ")" else { return nil }
            cursor = cursor.dropFirst()
            if let first = cursor.first, isSpaceSeparator(first) { cursor = cursor.dropFirst() }
        } else {
            guard cursor.count >= 4 else { return nil }
            area = cursor.prefix(3)
            cursor = cursor.dropFirst(3)
            guard area.allSatisfy(\.isASCIIPlainDigit), let sep = cursor.first, isSeparator(sep) else { return nil }
            cursor = cursor.dropFirst()
        }
        guard cursor.count == 8 else { return nil }
        let exchange = cursor.prefix(3)
        let separator = cursor[cursor.index(cursor.startIndex, offsetBy: 3)]
        let subscriber = cursor.suffix(4)
        guard exchange.allSatisfy(\.isASCIIPlainDigit), isSeparator(separator),
              subscriber.allSatisfy(\.isASCIIPlainDigit) else { return nil }
        return String(area) + String(exchange) + String(subscriber)
    }

    private static func isSeparator(_ char: Character) -> Bool {
        char == "-" || char == "." || isSpaceSeparator(char)
    }

    private static func isSpaceSeparator(_ char: Character) -> Bool {
        char == " " || char == "\u{00A0}"
    }

    /// US area codes whose every `[2-9]\d{6}` exchange is accepted by `PhoneNumberKit`'s US metadata.
    private static let usAreaCodes: Set<Int> = [
        201, 202, 203, 205, 206, 207, 208, 209, 210, 212, 213, 214, 215, 216, 217, 218, 219, 220, 223, 224,
        225, 227, 228, 229, 231, 234, 235, 239, 240, 248, 251, 252, 253, 254, 256, 260, 262, 267, 269, 270,
        272, 274, 276, 279, 281, 283,
        301, 302, 303, 304, 305, 307, 308, 309, 310, 312, 313, 314, 315, 316, 317, 318, 319, 320, 321, 323,
        324, 325, 326, 327, 329, 330, 331, 332, 334, 336, 337, 339, 341, 346, 347, 350, 351, 352, 353, 360,
        361, 363, 364, 369, 380, 385, 386,
        401, 402, 404, 405, 406, 407, 408, 409, 410, 412, 413, 414, 415, 417, 419, 423, 424, 425, 430, 432,
        434, 435, 440, 442, 443, 445, 447, 448, 458, 463, 464, 469, 470, 472, 475, 478, 479, 480, 484,
        501, 502, 503, 504, 505, 507, 508, 509, 510, 512, 513, 515, 516, 517, 518, 520, 530, 531, 534, 539,
        540, 541, 551, 557, 559, 561, 562, 563, 564, 567, 570, 571, 572, 573, 574, 575, 580, 582, 585, 586,
        601, 602, 603, 605, 606, 607, 608, 609, 610, 612, 614, 615, 616, 617, 618, 619, 620, 623, 626, 628,
        629, 630, 631, 636, 640, 641, 645, 646, 650, 651, 656, 657, 659, 660, 661, 662, 667, 669, 678, 680,
        681, 682, 686, 689,
        701, 702, 703, 704, 706, 707, 708, 712, 713, 714, 715, 716, 717, 718, 719, 720, 724, 725, 726, 727,
        728, 730, 731, 732, 734, 737, 738, 740, 743, 747, 748, 754, 757, 760, 762, 763, 765, 769, 770, 771,
        772, 773, 774, 775, 779, 781, 785, 786,
        800, 801, 802, 803, 804, 805, 806, 808, 810, 812, 813, 814, 815, 816, 817, 818, 820, 821, 826, 828,
        830, 831, 832, 833, 835, 838, 839, 840, 843, 844, 845, 847, 848, 850, 854, 855, 856, 857, 858, 859,
        860, 862, 863, 864, 865, 866, 870, 872, 877, 878, 888,
        900, 901, 903, 904, 906, 907, 908, 909, 910, 912, 913, 914, 915, 916, 917, 918, 919, 920, 925, 928,
        929, 930, 931, 934, 936, 937, 938, 940, 941, 943, 945, 947, 948, 949, 951, 952, 954, 956, 959, 970,
        971, 972, 973, 975, 978, 979, 980, 984, 985, 986, 989
    ]
}

private extension Character {
    var isASCIIPlainDigit: Bool {
        guard unicodeScalars.count == 1, let scalar = unicodeScalars.first else { return false }
        return ("0"..."9").contains(scalar)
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
        for card in GrannyDeduplication.deduplicate(cards) {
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

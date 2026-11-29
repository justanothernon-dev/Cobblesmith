import Foundation
import PhoneNumberKit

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
        let body = isRegionless ? raw[...] : raw.dropFirst()
        var digits: [Character] = []
        for scalar in body.unicodeScalars {
            switch scalar {
            case "0"..."9": digits.append(Character(scalar))
            case "-", "(", ")", ".": continue
            default:
                guard scalar.properties.isWhitespace else { return nil }
            }
        }
        if digits.count == 11, digits.first == "1" {
            digits.removeFirst()
        } else if digits.count != 10 || !isRegionless {
            return nil
        }
        guard digits[0] >= "2", digits[3] >= "2" else { return nil }
        let suffix = String(digits)
        let normalized = "+1" + suffix
        return IndexedContactHandle(normalized: normalized, exactKey: .phone(normalized),
                                    suffix: suffix, isRegionless: isRegionless)
    }
}

struct ContactCatalog {
    private var byName: [String: [ContactCard]] = [:]
    private var byHandle: [ContactHandleKey: [ContactCard]] = [:]

    init(cards: [ContactCard], normalizer: ContactHandleNormalizer) {
        for card in GrannyDeduplication.deduplicate(cards) {
            let phones = card.phoneHandles.map(normalizer.phone)
            let emails = card.emailHandles.map(normalizer.email)
            let normalized = ContactCard(
                id: card.id,
                displayName: card.displayName,
                givenName: card.givenName,
                familyName: card.familyName,
                nickname: card.nickname,
                organizationName: card.organizationName,
                phoneHandles: phones.map(\.normalized),
                emailHandles: emails.map(\.normalized),
                note: card.note
            )
            let keys = Set((phones + emails).filter { !$0.normalized.isEmpty }.flatMap(\.indexKeys))
            for key in keys {
                byHandle[key, default: []].append(normalized)
            }
            let names = [
                card.displayName, card.givenName, card.familyName,
                [card.givenName, card.familyName].joined(separator: " "), card.nickname, card.organizationName
            ]
            let tokens = names.flatMap { $0.components(separatedBy: CharacterSet.alphanumerics.inverted) }
            for key in Set((names + tokens).map(Self.nameKey)) where !key.isEmpty {
                byName[key, default: []].append(normalized)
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

import Foundation

enum ContactsBirthday {
    static func validated(_ value: String?) throws -> String? {
        guard let value else { return nil }
        guard !value.isEmpty else {
            throw ContactsErrors.usage(
                "Use YYYY-MM-DD or --MM-DD for a valid birthday, or --clear birthday to remove it."
            )
        }
        return try components(value).map(format)
    }

    static func components(_ value: String?) throws -> DateComponents? {
        guard let value, !value.isEmpty else { return nil }
        let error = ContactsErrors.usage("Use YYYY-MM-DD or --MM-DD for a valid birthday.")
        guard value.wholeMatch(of: /([0-9]{4}|-)-[0-9]{2}-[0-9]{2}/) != nil else { throw error }
        let parts = value.split(separator: "-").compactMap { Int($0) }
        let year = parts.count == 3 ? parts.first : nil
        guard year != 0 else { throw error }
        let month = parts[parts.count - 2]
        let day = parts[parts.count - 1]
        var components = DateComponents(calendar: Calendar(identifier: .gregorian), year: year ?? 2000,
                                        month: month, day: day)
        guard components.isValidDate else { throw error }
        components.year = year
        return components
    }

    static func format(_ components: DateComponents) -> String {
        guard let month = components.month, let day = components.day else { return "" }
        let year = components.year.map { String(format: "%04d", $0) } ?? "-"
        return year + String(format: "-%02d-%02d", month, day)
    }
}

extension ContactsPostalAddress {
    /// Parses `[label:]street|city|state|postalCode|country`, with optional trailing components.
    public static func parse(_ text: String) throws -> Self {
        let firstField = text.prefix { $0 != "|" }
        let labelEnd = firstField.firstIndex(of: ":")
        let label = labelEnd.map { text[..<$0].trimmingCharacters(in: .whitespacesAndNewlines) }
        let body = labelEnd.map { text[text.index(after: $0)...] } ?? text[...]
        var fields = body.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard fields.count <= 5, fields.contains(where: { !$0.isEmpty }), label != "" else {
            throw ContactsErrors.usage("Use [label:]street|city|state|postalCode|country for a postal address.")
        }
        fields += Array(repeating: "", count: 5 - fields.count)
        return Self(
            label: label, street: fields[0], city: fields[1], state: fields[2],
            postalCode: fields[3], country: fields[4]
        )
    }

    func matches(_ other: Self) -> Bool {
        if let label, label.caseInsensitiveCompare(other.label ?? "") != .orderedSame {
            return false
        }
        let components = zip(
            [street, city, state, postalCode, country],
            [other.street, other.city, other.state, other.postalCode, other.country]
        )
        return components.allSatisfy { expected, actual in
            expected.isEmpty || expected.caseInsensitiveCompare(actual) == .orderedSame
        }
    }
}

extension ContactsLabeledValue {
    /// Parses a labeled value while retaining the scheme of a bare URL.
    public static func parse(_ text: String, allowingURL: Bool = false) throws -> Self {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { throw ContactsErrors.usage("Supply a nonempty value.") }
        guard let colon = input.firstIndex(of: ":") else { return Self(value: input) }

        let head = input[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = input[input.index(after: colon)...]
        let opaqueSchemes: Set = ["data", "geo", "mailto", "sms", "tel", "urn"]
        if allowingURL, tail.hasPrefix("//") || opaqueSchemes.contains(head.lowercased()) {
            return Self(value: input)
        }

        let value = tail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty, !value.isEmpty else { throw ContactsErrors.usage("Use label:value with both parts set.") }
        return Self(label: head, value: value)
    }
}

struct ContactsValueRemovals {
    private let matches: Set<ContactsLabeledValue>

    init(_ values: [String], allowingURL: Bool = false, normalize: (String) -> String = { $0 }) throws {
        var matches = Set<ContactsLabeledValue>()
        for text in values {
            let parsed = try ContactsLabeledValue.parse(text, allowingURL: allowingURL)
            if let label = parsed.label {
                matches.insert(ContactsLabeledValue(value: text))
                matches.insert(ContactsLabeledValue(label: label.lowercased(), value: normalize(parsed.value)))
            } else {
                matches.insert(ContactsLabeledValue(value: normalize(parsed.value)))
            }
        }
        self.matches = matches
    }

    func contains(value: String, label: String?, rawValue: String? = nil) -> Bool {
        matches.contains(ContactsLabeledValue(value: rawValue ?? value))
            || matches.contains(ContactsLabeledValue(value: value))
            || matches.contains(ContactsLabeledValue(label: label?.lowercased(), value: value))
    }
}

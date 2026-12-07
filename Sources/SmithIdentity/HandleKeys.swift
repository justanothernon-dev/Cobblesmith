import Foundation

/// Shared Handle classification and NANP/international lookup-key expansion.
public enum HandleKeys {
    public static func looksLikeHandle(_ raw: String) -> Bool {
        isEmailHandle(raw) || raw.hasPrefix("urn:") || phoneDigits(raw) != nil
    }

    private static func isEmailHandle(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return false }
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return false }
        let domain = parts[1]
        return domain.contains(".") && !domain.hasPrefix(".") && !domain.hasSuffix(".")
    }

    public static func keys(_ raw: String) -> [String] {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.contains("@") { return [value.lowercased()] }
        guard let digits = phoneDigits(value) else { return [value] }
        if value.hasPrefix("+") {
            if digits.count == 11, digits.hasPrefix("1") {
                return ["+" + digits, digits, String(digits.dropFirst())]
            }
            // Explicit non-NANP international numbers must not collide on their trailing 10 digits.
            return ["+" + digits]
        }
        if digits.count == 10 {
            return ["+1" + digits, "1" + digits, digits]
        }
        if digits.count == 11, digits.hasPrefix("1") {
            return ["+" + digits, digits, String(digits.dropFirst())]
        }
        return [digits]
    }

    public static func phoneDigits(_ raw: String) -> String? {
        let digits = raw.unicodeScalars.filter(CharacterSet.decimalDigits.contains)
        let punctuation = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "+-()."))
        guard !digits.isEmpty, raw.unicodeScalars.allSatisfy({
            CharacterSet.decimalDigits.contains($0) || punctuation.contains($0)
        }) else { return nil }
        return digits.compactMap { Character(String($0)).wholeNumberValue }.map(String.init).joined()
    }
}

import Foundation

enum MessagesHandle {
    static func looksLikeHandle(_ raw: String) -> Bool {
        raw.contains("@") || raw.hasPrefix("urn:") || phoneDigits(raw) != nil
    }

    static func keys(_ raw: String) -> [String] {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.contains("@") { return [value.lowercased()] }
        guard let digits = phoneDigits(value) else { return [value] }
        return digits.count >= 10 ? [digits, String(digits.suffix(10))] : [digits]
    }

    private static func phoneDigits(_ raw: String) -> String? {
        let digits = raw.unicodeScalars.filter(CharacterSet.decimalDigits.contains)
        let punctuation = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "+-()."))
        guard !digits.isEmpty, raw.unicodeScalars.allSatisfy({
            CharacterSet.decimalDigits.contains($0) || punctuation.contains($0)
        }) else { return nil }
        return digits.compactMap { Character(String($0)).wholeNumberValue }.map(String.init).joined()
    }
}

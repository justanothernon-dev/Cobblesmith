// Keyed word, bigram and prefix token scheme adapted from mp-consulting/apple-mail-mcp (MIT License),
// modified for Cobblesmith.

import Foundation

/// One full-body search term. Every term of a query must match.
enum MailBodyTerm: Equatable, Sendable {
    /// Any word starting with this text.
    case prefix(String)
    /// This word exactly.
    case word(String)
    /// These words next to each other, in this order.
    case phrase([String])
}

/// What the index stores for one Email: distinct words with their hashes, and the hashes of adjacent pairs.
struct MailBodyDocument {
    let rowID: Int64
    let accountID: String
    let words: [String: UInt64]
    let bigrams: Set<UInt64>
}

/// Keyed hashes for words, bigrams and prefixes. Each kind hashes in its own domain so that, without the
/// key, a bigram token cannot be linked to the word tokens it came from.
struct MailBodyTokens: Sendable {
    static let minimumPrefix = 3
    static let maximumPrefix = 20
    /// Bounds the work one very large Email can cause.
    static let maximumWords = 200_000

    private let hasher: MailSipHash

    init(key: MailBodyIndexKey) {
        hasher = MailSipHash(key: key.bytes)
    }

    /// Identifies the key an index was built with, without revealing it.
    var check: Int64 { Int64(bitPattern: hash(0, "cobblesmith mail body index")) }

    func word(_ word: String) -> UInt64 { hash(1, word) }
    func bigram(_ first: String, _ second: String) -> UInt64 { hash(2, first + " " + second) }
    func prefix(_ prefix: some StringProtocol) -> UInt64 { hash(3, String(prefix)) }

    /// The prefixes a word is found under. A word shorter than `minimumPrefix` has none.
    func prefixes(of word: String) -> [UInt64] {
        let length = word.count
        guard length >= Self.minimumPrefix else { return [] }
        return (Self.minimumPrefix...min(length, Self.maximumPrefix)).map { prefix(word.prefix($0)) }
    }

    func document(rowID: Int64, accountID: String = "", text: String) -> MailBodyDocument {
        let words = Array(Self.words(in: text).prefix(Self.maximumWords))
        var hashes: [String: UInt64] = [:]
        for word in words where hashes[word] == nil { hashes[word] = self.word(word) }
        let bigrams = Set(zip(words, words.dropFirst()).map { bigram($0, $1) })
        return MailBodyDocument(rowID: rowID, accountID: accountID, words: hashes, bigrams: bigrams)
    }

    static func matches(_ term: MailBodyTerm, in text: String) -> Bool {
        let tokens = words(in: text)
        switch term {
        case let .word(word):
            return tokens.contains(word)
        case let .prefix(prefix):
            return tokens.contains { $0.hasPrefix(prefix) }
        case let .phrase(phrase):
            guard !phrase.isEmpty, tokens.count >= phrase.count else { return false }
            for index in 0...(tokens.count - phrase.count)
                where Array(tokens[index..<(index + phrase.count)]) == phrase {
                return true
            }
            return false
        }
    }

    /// The token as FTS5 stores it: 16 lowercase hex digits.
    static func text(_ token: UInt64) -> String {
        let hex = String(token, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    /// Words as the index sees them: case, diacritics and width folded, split on anything that is not a
    /// letter or a digit.
    static func words(in text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    /// A bare keyword matches as a prefix (a short one exactly). A quoted word matches exactly. Several
    /// words, quoted or joined as in an email address, match as a phrase.
    static func term(_ text: String, quoted: Bool) -> MailBodyTerm? {
        let words = words(in: text)
        guard let first = words.first else { return nil }
        if words.count > 1 { return .phrase(words) }
        return quoted || first.count < minimumPrefix ? .word(first) : .prefix(first)
    }

    private func hash(_ domain: UInt8, _ text: String) -> UInt64 {
        hasher.hash([domain] + Array(text.utf8))
    }
}

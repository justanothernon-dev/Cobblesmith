// Adapted from FluidInference/FluidUse v0.4.0 (Apache-2.0), Sources/FluidUse/Qwen/QwenBPETokenizer.swift.
import Foundation
import os
import SmithCore

/// Byte-level BPE tokenizer for Decision 3.0's Qwen `tokenizer.json`: NFC normalization, added tokens matched
/// literally, Qwen's split pattern, GPT-2 byte-to-unicode mapping, then merges by rank. It adds no special
/// tokens of its own; the prompt carries them as text.
final class D3Tokenizer: Sendable {
    private static let splitPattern =
        #"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|"#
            + #"\p{N}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+"#

    private let vocabulary: [String: Int]
    private let mergeRanks: [String: Int]
    /// Added tokens, longest first, so a longer token wins over one it contains.
    private let addedTokens: [(content: String, id: Int)]
    private let byteToCharacter: [Character]
    /// Encoded pieces; ordinary text repeats the same words, so this saves most of the merge loops.
    private let cache = OSAllocatedUnfairLock<[String: [Int]]>(initialState: [:])

    init(tokenizerJSONURL: URL) throws {
        guard let data = try? Data(contentsOf: tokenizerJSONURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = root["model"] as? [String: Any], model["type"] as? String == "BPE",
              let vocab = model["vocab"] as? [String: Int], let merges = model["merges"] as? [Any],
              let added = root["added_tokens"] as? [[String: Any]] else {
            throw D3Assets.invalid("tokenizer.json is not a byte-level BPE tokenizer")
        }
        var ranks: [String: Int] = [:]
        ranks.reserveCapacity(merges.count)
        for (rank, merge) in merges.enumerated() {
            let pair: [String]
            if let list = merge as? [String] {
                pair = list
            } else if let text = merge as? String {
                pair = text.split(separator: " ", maxSplits: 1).map(String.init)
            } else {
                pair = []
            }
            guard pair.count == 2 else { throw D3Assets.invalid("tokenizer.json has a malformed merge \(rank)") }
            ranks[pair[0] + "\u{0}" + pair[1]] = rank
        }
        vocabulary = vocab
        mergeRanks = ranks
        addedTokens = added.compactMap { entry -> (content: String, id: Int)? in
            guard let content = entry["content"] as? String, let tokenID = entry["id"] as? Int else { return nil }
            return (content, tokenID)
        }.sorted { $0.content.count > $1.content.count }
        byteToCharacter = Self.bytesToUnicode()
    }

    /// Token IDs for `text`, without any special tokens around it.
    func encode(_ text: String) throws -> [Int] {
        let splitter = try NSRegularExpression(pattern: Self.splitPattern)
        var ids: [Int] = []
        for (segment, addedID) in splitAddedTokens(text.precomposedStringWithCanonicalMapping) {
            if let addedID {
                ids.append(addedID)
                continue
            }
            let string = segment as NSString
            for match in splitter.matches(in: segment, range: NSRange(location: 0, length: string.length)) {
                ids += encodePiece(string.substring(with: match.range))
            }
        }
        return ids
    }

    func tokenID(for token: String) -> Int? {
        addedTokens.first { $0.content == token }?.id ?? vocabulary[token]
    }

    private func splitAddedTokens(_ text: String) -> [(String, Int?)] {
        var parts: [(String, Int?)] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            var earliest: (range: Range<Substring.Index>, id: Int)?
            for (content, tokenID) in addedTokens {
                guard let range = rest.range(of: content, options: .literal) else { continue }
                if let current = earliest, current.range.lowerBound <= range.lowerBound { continue }
                earliest = (range, tokenID)
            }
            guard let found = earliest else {
                parts.append((String(rest), nil))
                break
            }
            let before = rest[..<found.range.lowerBound]
            if !before.isEmpty { parts.append((String(before), nil)) }
            parts.append(("", found.id))
            rest = rest[found.range.upperBound...]
        }
        return parts
    }

    private func encodePiece(_ piece: String) -> [Int] {
        if let cached = cache.withLock({ $0[piece] }) { return cached }
        var symbols = piece.utf8.map { String(byteToCharacter[Int($0)]) }
        while symbols.count > 1, let index = bestMerge(in: symbols) {
            let left = symbols[index]
            let right = symbols[index + 1]
            // Merge every occurrence of this pair left to right, as the reference BPE does.
            var next: [String] = []
            next.reserveCapacity(symbols.count)
            var position = 0
            while position < symbols.count {
                if position < symbols.count - 1, symbols[position] == left, symbols[position + 1] == right {
                    next.append(left + right)
                    position += 2
                } else {
                    next.append(symbols[position])
                    position += 1
                }
            }
            symbols = next
        }
        let ids = symbols.compactMap { vocabulary[$0] }
        cache.withLock { storage in
            if storage.count > 100_000 { storage.removeAll(keepingCapacity: true) }
            storage[piece] = ids
        }
        return ids
    }

    /// The index of the adjacent pair with the lowest merge rank, or `nil` when no pair merges.
    private func bestMerge(in symbols: [String]) -> Int? {
        var best: (rank: Int, index: Int)?
        for index in 0..<(symbols.count - 1) {
            guard let rank = mergeRanks[symbols[index] + "\u{0}" + symbols[index + 1]] else { continue }
            if let current = best, current.rank <= rank { continue }
            best = (rank, index)
        }
        return best?.index
    }

    /// GPT-2's reversible byte to printable character table.
    private static func bytesToUnicode() -> [Character] {
        var bytes = Array(33...126) + Array(161...172) + Array(174...255)
        var codes = bytes
        var extra = 0
        for byte in 0..<256 where !bytes.contains(byte) {
            bytes.append(byte)
            codes.append(256 + extra)
            extra += 1
        }
        var table = [Character](repeating: " ", count: 256)
        for (byte, code) in zip(bytes, codes) {
            if let scalar = UnicodeScalar(code) { table[byte] = Character(scalar) }
        }
        return table
    }
}

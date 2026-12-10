// Adapted from FluidInference/FluidUse v0.4.0 (Apache-2.0), Sources/FluidUse/EmbeddingGemma2.
import Foundation
import SmithCore

/// Gemma BPE tokenizer for EmbeddingGemma 2 (`tokenizer.json`): spaces become `▁`, ranked merges run over
/// Unicode scalars, scalars outside the vocabulary fall back to UTF-8 bytes, and `<bos>` … `<eos>` wrap the
/// text. Merges run from a priority queue, so long text tokenizes in O(n log n). Tokens are keyed by UTF-8
/// bytes, not `String`: Swift string equality is canonical, which would merge distinct tokens such as CJK
/// compatibility ideographs with their unified forms.
public final class EmbeddingGemma2Tokenizer: Sendable {
    public let bosId: Int32
    public let eosId: Int32
    public let padId: Int32

    private let vocab: [[UInt8]: Int32]
    /// `left << 32 | right` → merge rank and the merged token's id.
    private let merges: [UInt64: MergeRule]
    private let byteIds: [Int32]
    private let unkId: Int32

    private struct MergeRule: Sendable {
        let rank: Int32
        let merged: Int32
    }

    public convenience init(tokenizerJSONURL: URL) throws {
        guard let data = try? Data(contentsOf: tokenizerJSONURL) else {
            throw Self.invalid("tokenizer.json is missing from \(tokenizerJSONURL.deletingLastPathComponent().path)")
        }
        try self.init(data: data)
    }

    public init(data: Data) throws {
        // Parsed from raw bytes: JSONSerialization drops a leading U+FEFF from keys, and `String`-keyed
        // dictionaries collapse canonical equivalents. Either would remap real tokens.
        var reader = TokenizerJSONReader(bytes: [UInt8](data))
        guard let parsed = reader.vocabAndMerges() else {
            throw Self.invalid("tokenizer.json is not a Gemma BPE tokenizer")
        }
        var vocab: [[UInt8]: Int32] = [:]
        vocab.reserveCapacity(parsed.vocab.count)
        for entry in parsed.vocab { vocab[entry.token] = entry.id }
        func tokenId(_ token: String) -> Int32? { vocab[Array(token.utf8)] }
        guard let bos = tokenId("<bos>"), let eos = tokenId("<eos>"), let pad = tokenId("<pad>") else {
            throw Self.invalid("tokenizer.json has no <bos>, <eos> or <pad>")
        }
        var merges: [UInt64: MergeRule] = [:]
        merges.reserveCapacity(parsed.merges.count)
        for (rank, pair) in parsed.merges.enumerated() {
            guard let left = vocab[pair.left], let right = vocab[pair.right],
                  let merged = vocab[pair.left + pair.right] else { continue }
            merges[Self.key(left, right)] = MergeRule(rank: Int32(rank), merged: merged)
        }
        let unknown = tokenId("<unk>") ?? 3
        self.vocab = vocab
        self.merges = merges
        unkId = unknown
        byteIds = (0..<256).map { tokenId(String(format: "<0x%02X>", $0)) ?? unknown }
        bosId = bos
        eosId = eos
        padId = pad
    }

    /// `<bos>` + tokens + `<eos>`, keeping the first `maxLength - 2` tokens of longer text.
    public func encode(_ text: String, maxLength: Int) -> [Int32] {
        [bosId] + tokenize(text).prefix(max(maxLength - 2, 0)) + [eosId]
    }

    /// Token ids without special tokens.
    public func tokenize(_ text: String) -> [Int32] {
        let space = vocab[Array("\u{2581}".utf8)] ?? unkId
        var ids: [Int32] = []
        for scalar in text.unicodeScalars {
            if scalar == " " {
                ids.append(space)
                continue
            }
            let bytes = Array(String(scalar).utf8)
            if let known = vocab[bytes] {
                ids.append(known)
            } else {
                for byte in bytes { ids.append(byteIds[Int(byte)]) }
            }
        }
        return merge(ids)
    }

    /// Applies merges lowest rank first over a linked list of live positions.
    private func merge(_ initial: [Int32]) -> [Int32] {
        let count = initial.count
        guard count > 1 else { return initial }
        var ids = initial
        var next = Array(1...count)  // `count` marks the end
        var previous = Array(-1..<(count - 1))
        var alive = [Bool](repeating: true, count: count)
        var heap = MergeHeap()
        func offer(_ position: Int, _ following: Int) {
            guard position >= 0, following < count,
                  let rule = merges[Self.key(ids[position], ids[following])] else { return }
            heap.push(.init(rank: rule.rank, position: Int32(position), left: ids[position], right: ids[following]))
        }
        for index in 0..<(count - 1) { offer(index, index + 1) }
        while let candidate = heap.pop() {
            let position = Int(candidate.position)
            let right = next[position]
            guard alive[position], right < count, ids[position] == candidate.left, ids[right] == candidate.right,
                  let rule = merges[Self.key(candidate.left, candidate.right)] else { continue }
            ids[position] = rule.merged
            alive[right] = false
            next[position] = next[right]
            if next[right] < count { previous[next[right]] = position }
            offer(previous[position], position)
            offer(position, next[position])
        }
        var result: [Int32] = []
        result.reserveCapacity(count)
        var index = 0
        while index < count {
            result.append(ids[index])
            index = next[index]
        }
        return result
    }

    private static func key(_ left: Int32, _ right: Int32) -> UInt64 {
        UInt64(UInt32(bitPattern: left)) << 32 | UInt64(UInt32(bitPattern: right))
    }

    private static func invalid(_ reason: String) -> SmithError {
        SmithError(
            code: "model_asset_invalid",
            message: "Invalid EmbeddingGemma 2 asset: \(reason).",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Run cobble ml warm --models embeddings to restore the model files."
        )
    }
}

/// Min-heap of merge candidates ordered by rank, then by position (leftmost first, as the reference does).
private struct MergeHeap {
    struct Entry {
        let rank: Int32
        let position: Int32
        let left: Int32
        let right: Int32

        func precedes(_ other: Entry) -> Bool {
            rank != other.rank ? rank < other.rank : position < other.position
        }
    }

    private var entries: [Entry] = []

    mutating func push(_ entry: Entry) {
        entries.append(entry)
        var child = entries.count - 1
        while child > 0 {
            let parent = (child - 1) / 2
            guard entries[child].precedes(entries[parent]) else { break }
            entries.swapAt(child, parent)
            child = parent
        }
    }

    mutating func pop() -> Entry? {
        guard let first = entries.first else { return nil }
        let last = entries.removeLast()
        guard !entries.isEmpty else { return first }
        entries[0] = last
        var parent = 0
        while true {
            let left = 2 * parent + 1
            let right = left + 1
            var best = parent
            if left < entries.count, entries[left].precedes(entries[best]) { best = left }
            if right < entries.count, entries[right].precedes(entries[best]) { best = right }
            guard best != parent else { break }
            entries.swapAt(parent, best)
            parent = best
        }
        return first
    }
}

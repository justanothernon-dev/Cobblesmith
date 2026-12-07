// Adapted from FluidInference/FluidUse v0.4.0 (Apache-2.0), Sources/FluidUse/EmbeddingGemma2.
import Foundation

/// Just enough JSON to read `model.vocab` (token → id) and `model.merges` ([left, right] pairs) with every
/// string kept as its exact UTF-8 bytes.
struct TokenizerJSONReader {
    struct VocabEntry {
        let token: [UInt8]
        let id: Int32
    }

    struct MergePair {
        let left: [UInt8]
        let right: [UInt8]
    }

    let bytes: [UInt8]
    private var index = 0

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func vocabAndMerges() -> (vocab: [VocabEntry], merges: [MergePair])? {
        guard seek(key: "model") else { return nil }
        let modelStart = index
        guard seek(key: "vocab"), let vocab = readVocab() else { return nil }
        // `merges` follows `vocab` in a serialized tokenizer; looking there first keeps a vocabulary entry
        // spelled "merges" from being mistaken for the key.
        let afterVocab = index
        if seek(key: "merges"), let merges = readMerges() { return (vocab, merges) }
        index = modelStart
        guard afterVocab > modelStart, seek(key: "merges"), let merges = readMerges() else { return nil }
        return (vocab, merges)
    }

    private mutating func readVocab() -> [VocabEntry]? {
        guard skipSpace(), consume("{") else { return nil }
        var vocab: [VocabEntry] = []
        vocab.reserveCapacity(262_144)
        while skipSpace(), !consume("}") {
            _ = consume(",")
            _ = skipSpace()
            guard let token = string(), skipSpace(), consume(":"), skipSpace(), let value = integer() else {
                return nil
            }
            vocab.append(VocabEntry(token: token, id: Int32(value)))
        }
        return vocab
    }

    private mutating func readMerges() -> [MergePair]? {
        guard skipSpace(), consume("[") else { return nil }
        var merges: [MergePair] = []
        merges.reserveCapacity(600_000)
        while skipSpace(), !consume("]") {
            _ = consume(",")
            guard skipSpace(), consume("["), skipSpace(), let left = string(), skipSpace(), consume(","),
                  skipSpace(), let right = string(), skipSpace(), consume("]") else { return nil }
            merges.append(MergePair(left: left, right: right))
        }
        return merges
    }

    /// Moves past the next `"key":` at or after the cursor.
    private mutating func seek(key: String) -> Bool {
        let pattern = Array("\"\(key)\"".utf8)
        while index + pattern.count <= bytes.count {
            if bytes[index] == pattern[0], bytes[index..<(index + pattern.count)].elementsEqual(pattern) {
                index += pattern.count
                if skipSpace(), consume(":") { return true }
            } else {
                index += 1
            }
        }
        return false
    }

    @discardableResult
    private mutating func skipSpace() -> Bool {
        while index < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[index]) { index += 1 }
        return index < bytes.count
    }

    private mutating func consume(_ character: Unicode.Scalar) -> Bool {
        guard index < bytes.count, bytes[index] == UInt8(ascii: character) else { return false }
        index += 1
        return true
    }

    private mutating func integer() -> Int? {
        var value = 0
        var digits = 0
        while index < bytes.count, (0x30...0x39).contains(bytes[index]), digits < 10 {
            value = value * 10 + Int(bytes[index] - 0x30)
            index += 1
            digits += 1
        }
        return digits > 0 && value <= Int(Int32.max) ? value : nil
    }

    private mutating func string() -> [UInt8]? {
        guard consume("\"") else { return nil }
        var out: [UInt8] = []
        var pendingHigh: UInt32?
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte == UInt8(ascii: "\"") { return out }
            guard byte == UInt8(ascii: "\\") else {
                out.append(byte)
                continue
            }
            guard appendEscape(to: &out, pendingHigh: &pendingHigh) else { return nil }
        }
        return nil
    }

    /// JSON's single-character escapes; any other escaped byte (`\"`, `\\`, `\/`) stands for itself.
    private static let controlEscapes: [UInt8: UInt8] = [
        UInt8(ascii: "n"): 0x0A, UInt8(ascii: "t"): 0x09, UInt8(ascii: "r"): 0x0D,
        UInt8(ascii: "b"): 0x08, UInt8(ascii: "f"): 0x0C
    ]

    /// Reads the escape after a backslash; a UTF-16 high surrogate waits in `pendingHigh` for its pair.
    private mutating func appendEscape(to out: inout [UInt8], pendingHigh: inout UInt32?) -> Bool {
        guard index < bytes.count else { return false }
        let escape = bytes[index]
        index += 1
        guard escape == UInt8(ascii: "u") else {
            out.append(Self.controlEscapes[escape] ?? escape)
            return true
        }
        guard let unit = hexUnit() else { return false }
        if (0xD800..<0xDC00).contains(unit) {
            pendingHigh = unit
            return true
        }
        var scalarValue = unit
        if let high = pendingHigh, (0xDC00..<0xE000).contains(unit) {
            scalarValue = 0x10000 + ((high - 0xD800) << 10) + (unit - 0xDC00)
        }
        pendingHigh = nil
        guard let scalar = Unicode.Scalar(scalarValue) else { return false }
        out += Array(String(Character(scalar)).utf8)
        return true
    }

    /// The four hex digits of a `\u` escape.
    private mutating func hexUnit() -> UInt32? {
        guard index + 4 <= bytes.count else { return nil }
        var unit: UInt32 = 0
        for byte in bytes[index..<(index + 4)] {
            guard let digit = Character(Unicode.Scalar(byte)).hexDigitValue else { return nil }
            unit = unit << 4 | UInt32(digit)
        }
        index += 4
        return unit
    }
}

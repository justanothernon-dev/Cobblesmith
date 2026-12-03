// SipHash-2-4 adapted from mp-consulting/apple-mail-mcp (MIT License), modified for Cobblesmith.

/// SipHash-2-4, a keyed PRF with a 128-bit key and a 64-bit output.
/// The body index stores only these hashes, which mean nothing without the key.
struct MailSipHash: Sendable {
    private let keyLow: UInt64
    private let keyHigh: UInt64

    /// `key` must hold 16 bytes.
    init(key: [UInt8]) {
        precondition(key.count == 16, "SipHash needs a 16-byte key")
        keyLow = Self.littleEndian(key[0..<8])
        keyHigh = Self.littleEndian(key[8..<16])
    }

    func hash(_ data: some Collection<UInt8>) -> UInt64 {
        var state = State(keyLow: keyLow, keyHigh: keyHigh)
        var block: UInt64 = 0
        var filled: UInt64 = 0
        for byte in data {
            block |= UInt64(byte) << (8 * filled)
            filled += 1
            if filled == 8 {
                state.compress(block)
                block = 0
                filled = 0
            }
        }
        state.compress(block | (UInt64(truncatingIfNeeded: data.count) << 56))
        return state.finalize()
    }

    private static func littleEndian(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        bytes.enumerated().reduce(0) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
    }

    private struct State {
        private var first: UInt64
        private var second: UInt64
        private var third: UInt64
        private var fourth: UInt64

        init(keyLow: UInt64, keyHigh: UInt64) {
            first = 0x736f_6d65_7073_6575 ^ keyLow
            second = 0x646f_7261_6e64_6f6d ^ keyHigh
            third = 0x6c79_6765_6e65_7261 ^ keyLow
            fourth = 0x7465_6462_7974_6573 ^ keyHigh
        }

        mutating func compress(_ block: UInt64) {
            fourth ^= block
            round()
            round()
            first ^= block
        }

        mutating func finalize() -> UInt64 {
            third ^= 0xff
            for _ in 0..<4 { round() }
            return first ^ second ^ third ^ fourth
        }

        private mutating func round() {
            first &+= second
            second = Self.rotate(second, 13) ^ first
            first = Self.rotate(first, 32)
            third &+= fourth
            fourth = Self.rotate(fourth, 16) ^ third
            first &+= fourth
            fourth = Self.rotate(fourth, 21) ^ first
            third &+= second
            second = Self.rotate(second, 17) ^ third
            third = Self.rotate(third, 32)
        }

        private static func rotate(_ value: UInt64, _ bits: UInt64) -> UInt64 {
            (value << bits) | (value >> (64 - bits))
        }
    }
}

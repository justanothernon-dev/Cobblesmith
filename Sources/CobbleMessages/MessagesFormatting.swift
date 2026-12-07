import Foundation
import SmithCore

public typealias MessagesTimeParser = SmithTimeParser

/// Pure presentation and classification helpers shared by Messages reads.
enum MessagesFormatting {
    private static let tapbackEmoji: [String: String] = [
        "heart": "❤️", "like": "👍", "dislike": "👎",
        "laugh": "😂", "emphasize": "‼️", "question": "❓",
        // Beeper represents sticker tapbacks with the synthetic key "sticker".
        "sticker": "🖼️"
    ]
    private static let tollFreePrefixes: Set<String> = ["800", "888", "877", "866", "855", "844", "833"]

    /// Maps a Beeper tapback key to its Unicode emoji; custom emoji (and unknown keys) pass through verbatim.
    static func emoji(forReactionKey key: String, isEmoji: Bool) -> String {
        isEmoji ? key : (tapbackEmoji[key.lowercased()] ?? key)
    }

    /// POSIX single-quotes a shell argument when it contains characters such as `;` or spaces.
    static func shellQuoted(_ value: String) -> String {
        let safe = value.unicodeScalars.allSatisfy { scalar in
            ("A"..."Z").contains(scalar) || ("a"..."z").contains(scalar)
                || ("0"..."9").contains(scalar) || "._/@:+-".unicodeScalars.contains(scalar)
        }
        if !value.isEmpty, safe { return value }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func threadCommand(for conversationId: String) -> String {
        "cobble messages thread \(shellQuoted(conversationId))"
    }

    /// True for short codes, US/NANP toll-free numbers, RCS business (`@rbm.goog`), and `urn:biz:` Handles.
    static func isAutomatedHandle(_ handle: String) -> Bool {
        let lowered = handle.lowercased()
        if lowered.hasSuffix("@rbm.goog") || lowered.hasPrefix("urn:biz:") {
            return true
        }
        if lowered.hasSuffix("(smsft)") {
            let code = lowered.dropLast("(smsft)".count)
            return (5...6).contains(code.count) && code.allSatisfy(\.isNumber)
        }
        guard !lowered.contains("@"), lowered.rangeOfCharacter(from: .letters) == nil else {
            return false
        }
        let digits = lowered.filter(\.isNumber)
        if !lowered.hasPrefix("+"), (5...6).contains(digits.count), digits.count == lowered.count {
            return true
        }
        let national = digits.count == 11 && digits.hasPrefix("1") ? String(digits.dropFirst()) : digits
        return national.count == 10 && tollFreePrefixes.contains(String(national.prefix(3)))
    }

    static func timestampString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    // The short integer representation is Cocoa seconds, the current one is nanoseconds.
    static let cocoaSecondsThreshold: Int64 = 9_999_999_999

    static func cocoaDate(_ raw: Int64) -> Date {
        let seconds = raw.magnitude <= UInt64(cocoaSecondsThreshold) ? Double(raw) : Double(raw) / 1_000_000_000
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    /// Converts a Date to Cocoa nanoseconds clamped to `Int64` bounds so extreme dates never trap.
    static func cocoaNanoseconds(_ date: Date, rounding: FloatingPointRoundingRule) -> Int64 {
        let scaled = (date.timeIntervalSinceReferenceDate * 1_000_000_000).rounded(rounding)
        if !scaled.isFinite { return scaled.sign == .minus ? Int64.min : Int64.max }
        // `Double(Int64.max)` rounds up to `2^63`, which overflows `Int64(...)`; clamp just below it.
        let upper = 9_223_372_036_854_774_784.0
        let lower = -9_223_372_036_854_775_808.0
        if scaled >= upper { return Int64.max }
        if scaled <= lower { return Int64.min }
        return Int64(scaled)
    }

    /// Deterministic ordering across Beeper multipart siblings (`GUID_-1` < `GUID` < `GUID_1` < ...).
    static func partOrder(for messageId: String) -> Int {
        guard let separator = messageId.lastIndex(of: "_") else { return 0 }
        let suffix = messageId[messageId.index(after: separator)...]
        return Int(suffix) ?? 0
    }

    struct MessageSortKey: Comparable {
        let timestamp: Date
        let rowId: Int64
        let partOrder: Int

        init(_ message: EngineMessageSnapshot) {
            timestamp = message.timestamp
            rowId = message.rowId
            partOrder = MessagesFormatting.partOrder(for: message.id)
        }

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp < rhs.timestamp }
            if lhs.rowId != rhs.rowId { return lhs.rowId < rhs.rowId }
            return lhs.partOrder < rhs.partOrder
        }
    }

    static func milliseconds(_ date: Date) -> Int64 {
        let scaled = (date.timeIntervalSince1970 * 1000).rounded(.down)
        if !scaled.isFinite { return scaled.sign == .minus ? Int64.min : Int64.max }
        let upper = 9_223_372_036_854_774_784.0
        let lower = -9_223_372_036_854_775_808.0
        if scaled >= upper { return Int64.max }
        if scaled <= lower { return Int64.min }
        return Int64(scaled)
    }
}

/// Opaque base64 timestamp, row ID, and multipart index page cursor ordered newest-first.
public struct MessagesCursor: Equatable, Sendable {
    public let timestampMs: Int64
    public let rowId: Int64
    private let timestamp: Double?
    private let partOrder: Int

    init(timestampMs: Int64, rowId: Int64, partOrder: Int = 0) {
        self.timestampMs = timestampMs
        self.rowId = rowId
        timestamp = nil
        self.partOrder = partOrder
    }

    init(conversation: EngineConversationSnapshot) {
        self.init(
            timestampMs: MessagesFormatting.milliseconds(conversation.timestamp ?? .distantPast),
            rowId: conversation.rowId
        )
    }

    init(message: EngineMessageSnapshot) {
        timestampMs = MessagesFormatting.milliseconds(message.timestamp)
        rowId = message.rowId
        timestamp = message.timestamp.timeIntervalSinceReferenceDate
        partOrder = MessagesFormatting.partOrder(for: message.id)
    }

    init(token: String) throws {
        let parts = Data(base64Encoded: token)
            .flatMap { String(data: $0, encoding: .utf8) }?
            .split(separator: ":", omittingEmptySubsequences: false)
        if let parts, (2...4).contains(parts.count),
           let stamp = Int64(parts[0]), let row = Int64(parts[1]) {
            let precision = parts.count >= 3 ? Double(parts[2]) : nil
            let part = parts.count == 4 ? Int(parts[3]) : 0
            let precisionOK = parts.count == 2 || precision?.isFinite == true
            if precisionOK, let part {
                timestampMs = stamp
                rowId = row
                timestamp = precision
                partOrder = part
                return
            }
        }
        throw SmithError(
            code: "usage_error",
            message: "Invalid --cursor value.",
            exitCode: .usageError,
            hint: "Pass the meta.nextCursor value from the previous page unchanged."
        )
    }

    public var token: String {
        let precision = timestamp.map { ":\($0)" } ?? ""
        let partSuffix = partOrder != 0 && timestamp != nil ? ":\(partOrder)" : ""
        return Data("\(timestampMs):\(rowId)\(precision)\(partSuffix)".utf8).base64EncodedString()
    }

    /// True when `other` sorts strictly after this cursor in newest-first order.
    func precedes(_ other: MessagesCursor) -> Bool {
        if timestampMs != other.timestampMs {
            return other.timestampMs < timestampMs
        }
        if let timestamp, let otherTimestamp = other.timestamp, timestamp != otherTimestamp {
            return otherTimestamp < timestamp
        }
        if rowId != other.rowId {
            return other.rowId < rowId
        }
        return other.partOrder < partOrder
    }
}

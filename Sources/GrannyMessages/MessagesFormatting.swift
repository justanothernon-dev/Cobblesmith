import Foundation
import GrannyCore

/// Parses `--since`, `--before`, and `--context-since` values into absolute instants.
public enum MessagesTimeParser {
    private static let relativeUnits: [Character: TimeInterval] = [
        "m": 60, "h": 3600, "d": 86_400, "w": 604_800
    ]

    /// Accepts `20m`, `12h`, `3d`, `2w`, `today`, `yesterday`, `YYYY-MM-DD`, and ISO-8601
    /// timestamps; naive dates and timestamps are read in `calendar`'s time zone.
    public static func parse(
        _ raw: String,
        now: Date,
        calendar: Calendar = .current
    ) throws -> Date {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = value.lowercased()
        if lowered == "today" {
            return calendar.startOfDay(for: now)
        }
        if lowered == "yesterday" {
            let startOfToday = calendar.startOfDay(for: now)
            if let start = calendar.date(byAdding: .day, value: -1, to: startOfToday) {
                return start
            }
        }
        if let unit = lowered.last, let seconds = relativeUnits[unit],
           let amount = Int(lowered.dropLast()), amount >= 0 {
            return now.addingTimeInterval(-Double(amount) * seconds)
        }
        if let date = absoluteDate(value, calendar: calendar) {
            return date
        }
        throw GrannyError(
            code: "usage_error",
            message: "Invalid time value \"\(raw)\".",
            exitCode: .usageError,
            hint: "Use 20m, 12h, 3d, 2w, today, yesterday, YYYY-MM-DD, or an ISO-8601 timestamp."
        )
    }

    private static func absoluteDate(_ value: String, calendar: Calendar) -> Date? {
        let isoOptions: [ISO8601DateFormatter.Options] = [
            .withInternetDateTime,
            [.withInternetDateTime, .withFractionalSeconds]
        ]
        for options in isoOptions {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = options
            if let date = formatter.date(from: value) {
                return date
            }
        }
        for pattern in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.isLenient = false
            formatter.dateFormat = pattern
            if let date = formatter.date(from: value) {
                return date
            }
        }
        return nil
    }
}

/// Pure presentation and classification helpers shared by Messages reads.
enum MessagesFormatting {
    private static let tapbackEmoji: [String: String] = [
        "heart": "❤️", "like": "👍", "dislike": "👎",
        "laugh": "😂", "emphasize": "‼️", "question": "❓"
    ]
    private static let tollFreePrefixes: Set<String> = ["800", "888", "877", "866", "855", "844", "833"]

    /// Maps a Beeper tapback key to its Unicode emoji; custom emoji (and unknown keys) pass through verbatim.
    static func emoji(forReactionKey key: String, isEmoji: Bool) -> String {
        isEmoji ? key : (tapbackEmoji[key] ?? key)
    }

    /// True for short codes, US/NANP toll-free numbers, RCS business (`@rbm.goog`), and `urn:biz:` Handles.
    static func isAutomatedHandle(_ handle: String) -> Bool {
        let lowered = handle.lowercased()
        if lowered.hasSuffix("@rbm.goog") || lowered.hasPrefix("urn:biz:") {
            return true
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

    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }
}

/// Opaque base64 `(timestampMs, rowId)` page cursor ordered newest-first.
struct MessagesCursor: Equatable {
    let timestampMs: Int64
    let rowId: Int64

    init(timestampMs: Int64, rowId: Int64) {
        self.timestampMs = timestampMs
        self.rowId = rowId
    }

    init(conversation: EngineConversationSnapshot) {
        timestampMs = MessagesFormatting.milliseconds(conversation.timestamp ?? .distantPast)
        rowId = conversation.rowId
    }

    init(token: String) throws {
        let parts = Data(base64Encoded: token)
            .flatMap { String(data: $0, encoding: .utf8) }?
            .split(separator: ":")
        guard let parts, parts.count == 2, let stamp = Int64(parts[0]), let row = Int64(parts[1]) else {
            throw GrannyError(
                code: "usage_error",
                message: "Invalid --cursor value.",
                exitCode: .usageError,
                hint: "Pass the meta.nextCursor value from the previous page unchanged."
            )
        }
        timestampMs = stamp
        rowId = row
    }

    var token: String {
        Data("\(timestampMs):\(rowId)".utf8).base64EncodedString()
    }

    /// True when `other` sorts strictly after this cursor in newest-first `(timestamp, rowId)` order.
    func precedes(_ other: MessagesCursor) -> Bool {
        other.timestampMs < timestampMs || (other.timestampMs == timestampMs && other.rowId < rowId)
    }
}

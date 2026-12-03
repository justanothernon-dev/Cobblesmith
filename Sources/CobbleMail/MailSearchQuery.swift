import Foundation
import SmithCore

struct MailSearchQuery {
    enum Filter: Equatable {
        case read(Bool), flagged, from(String), recipient(String), subject(String)
        case after(Int64), before(Int64), attachment, mailbox(String), noTrash
    }

    var filters: [Filter] = []
    var accounts: [String] = []

    init() {}

    init(_ text: String, now: Date = Date()) throws {
        for token in try Self.tokens(text) {
            let parts = token.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw Self.unsupported(token) }
            let key = parts[0].lowercased()
            let value = String(parts[1])
            guard !value.isEmpty else { throw Self.invalid(key) }
            if key == "account" {
                accounts.append(value.lowercased())
            } else {
                filters.append(try Self.filter(key, value, now: now))
            }
        }
    }

    private static func filter(_ key: String, _ value: String, now: Date) throws -> Filter {
        let flags: [String: Filter] = ["is:unread": .read(false), "is:read": .read(true),
                                       "is:starred": .flagged, "is:flagged": .flagged,
                                       "has:attachment": .attachment, "-in:trash": .noTrash]
        if let flag = flags[key + ":" + value.lowercased()] { return flag }
        switch key {
        case "mailbox", "label": return .mailbox(value)
        case "from": return .from(value)
        case "to": return .recipient(value)
        case "subject": return .subject(value)
        case "after": return .after(try midnight(value))
        case "before": return .before(try midnight(value))
        case "newer_than": return .after(try relative(value, now: now))
        case "older_than": return .before(try relative(value, now: now))
        default: throw unsupported("\(key):\(value)")
        }
    }

    private static func midnight(_ value: String) throws -> Int64 {
        let format = Date.ISO8601FormatStyle().year().month().day()
        guard let date = try? format.parse(value), format.format(date) == value else { throw invalid(value) }
        return Int64(date.timeIntervalSince1970)
    }

    private static func relative(_ value: String, now: Date) throws -> Int64 {
        let units: [Character: Int64] = ["d": 86_400, "w": 604_800, "m": 2_592_000, "y": 31_536_000]
        guard let unit = value.last, let seconds = units[unit],
              let count = Int64(value.dropLast()), count > 0 else { throw invalid(value) }
        let (offset, overflow) = count.multipliedReportingOverflow(by: seconds)
        let (timestamp, underflow) = Int64(now.timeIntervalSince1970).subtractingReportingOverflow(offset)
        guard !overflow, !underflow else { throw invalid(value) }
        return timestamp
    }

    private static func tokens(_ text: String) throws -> [String] {
        var result: [String] = []
        var token = ""
        var quoted = false
        for character in text {
            if character == "\"" { quoted.toggle() } else if character.isWhitespace && !quoted {
                if !token.isEmpty { result.append(token) }
                token = ""
            } else { token.append(character) }
        }
        guard !quoted else { throw invalid("unclosed quote") }
        if !token.isEmpty { result.append(token) }
        return joinedTextValues(result)
    }

    // Shells strip quotes around a field value before the CLI receives its arguments.
    // A new operator always ends the preceding value, including an unsupported operator.
    private static func joinedTextValues(_ tokens: [String]) -> [String] {
        let textFields: Set<String> = ["subject", "from", "to", "label", "mailbox", "account"]
        var terms: [String] = []
        var acceptsWords = false
        for token in tokens {
            if acceptsWords && !token.contains(":") {
                terms[terms.count - 1] += " " + token
            } else {
                terms.append(token)
                let field = token.prefix { $0 != ":" }.lowercased()
                acceptsWords = token.contains(":") && textFields.contains(field)
            }
        }
        return terms
    }

    private static func invalid(_ value: String) -> SmithError {
        SmithError(code: "invalid_search_query", message: "Invalid Mail search value: \(value).", exitCode: .usageError)
    }

    private static func unsupported(_ token: String) -> SmithError {
        SmithError(code: "unsupported_search_operator", message: "Unsupported Mail search term: \(token).",
                   exitCode: .usageError, hint: "Use Mail.app or a provider-native mail connector.")
    }
}

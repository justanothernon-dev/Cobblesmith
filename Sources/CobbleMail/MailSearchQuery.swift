import Foundation
import SmithCore

struct MailSearchQuery {
    enum Filter: Equatable {
        case read(Bool), flagged, from(String), recipient(String), subject(String)
        case after(Int64), before(Int64), attachment, mailbox(String), noTrash
    }

    private typealias Token = (text: String, phrase: Bool)

    var filters: [Filter] = []
    var accounts: [String] = []
    /// Bare keywords and quoted phrases, matched against the local full-body index.
    var terms: [MailBodyTerm] = []

    init() {}

    init(_ text: String, now: Date = Date()) throws {
        try self.init(parsedTokens: try Self.tokens(text), now: now)
    }

    /// Search operators whose values may span several words, in one CLI argument or across text tokens.
    private static let multiWordFields: Set<String> = ["subject", "from", "to", "label", "mailbox", "account"]

    /// Preserves separate CLI arguments so `subject:Invoice refund` stays a subject filter plus a body keyword.
    init(arguments: [String], now: Date = Date()) throws {
        let parsed: [Token]
        if arguments.count <= 1 {
            parsed = try Self.tokens(arguments.first ?? "")
        } else {
            parsed = try arguments.flatMap { argument -> [Token] in
                if argument.contains(":"), !argument.hasPrefix("\"") {
                    let parts = argument.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                    let key = parts[0].lowercased()
                    if Self.multiWordFields.contains(key), !argument.contains("\"") {
                        return [(argument, false)]
                    }
                }
                return try Self.tokens(argument)
            }
        }
        try self.init(parsedTokens: parsed, now: now)
    }

    private init(parsedTokens: [Token], now: Date) throws {
        for (token, quoted) in parsedTokens {
            let parts = token.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard !quoted, parts.count == 2 else {
                guard let term = MailBodyTokens.term(token, quoted: quoted) else { throw Self.invalid(token) }
                terms.append(term)
                continue
            }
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

    /// A token that opens with a quote is a phrase. A quote inside a token only groups an operator's value.
    private static func tokens(_ text: String) throws -> [Token] {
        var result: [Token] = []
        var token = ""
        var quoted = false
        var phrase = false
        for character in text {
            if character == "\"" {
                if !quoted, token.isEmpty { phrase = true }
                quoted.toggle()
            } else if character.isWhitespace && !quoted {
                if !token.isEmpty { result.append((token, phrase)) }
                token = ""
                phrase = false
            } else { token.append(character) }
        }
        guard !quoted else { throw invalid("unclosed quote") }
        if !token.isEmpty { result.append((token, phrase)) }
        return joinedTextValues(result)
    }

    // Shells strip quotes around a field value before the CLI receives its arguments.
    // A new operator always ends the preceding value, including an unsupported operator.
    // A quoted phrase also ends it, so a phrase after a field value still searches Email bodies.
    private static func joinedTextValues(_ tokens: [Token]) -> [Token] {
        var terms: [Token] = []
        var acceptsWords = false
        for (token, phrase) in tokens {
            if acceptsWords && !phrase && !token.contains(":") {
                terms[terms.count - 1].text += " " + token
            } else {
                terms.append((token, phrase))
                let field = token.prefix { $0 != ":" }.lowercased()
                acceptsWords = !phrase && token.contains(":") && multiWordFields.contains(field)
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

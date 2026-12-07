import Foundation

/// Parses CLI `--since` and `--before` strings into absolute instants.
public enum SmithTimeParser {
    public static func parse(
        _ raw: String,
        now: Date,
        calendar: Calendar = .current
    ) throws -> Date {
        throw SmithError(code: "unimplemented", message: "SmithTimeParser.parse stub")
    }

    public static func parseUpperBound(
        _ raw: String,
        now: Date,
        calendar: Calendar = .current
    ) throws -> Date {
        throw SmithError(code: "unimplemented", message: "SmithTimeParser.parseUpperBound stub")
    }
}

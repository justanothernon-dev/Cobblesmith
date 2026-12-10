import Foundation

/// Shared grapheme-safe (`Character`) text truncator used across summary views.
public enum SmithTextTruncation {
    /// Trims leading/trailing whitespace and truncates to at most `maxCharacters` extended grapheme clusters,
    /// preferring the last whitespace boundary at `>= maxCharacters * 3 / 4` and appending `"…"`.
    public static func truncate(_ text: String, maxCharacters: Int) -> (text: String, truncated: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard maxCharacters > 0 else {
            return ("", !trimmed.isEmpty)
        }
        guard let overflowStart = trimmed.index(
            trimmed.startIndex, offsetBy: maxCharacters, limitedBy: trimmed.endIndex
        ), overflowStart < trimmed.endIndex else {
            return (trimmed, false)
        }
        guard maxCharacters >= 2 else {
            return ("…", true)
        }

        let limit = maxCharacters - 1
        let hardEnd = trimmed.index(trimmed.startIndex, offsetBy: limit)
        let prefix = trimmed[..<hardEnd]
        let minBoundaryOffset = (limit * 3) / 4

        var cutSlice: Substring = prefix
        if !trimmed[hardEnd].isWhitespace {
            let minBoundaryIndex = trimmed.index(trimmed.startIndex, offsetBy: minBoundaryOffset)
            if let lastSpace = prefix.lastIndex(where: \.isWhitespace), lastSpace >= minBoundaryIndex {
                cutSlice = trimmed[..<lastSpace]
            }
        }

        while let last = cutSlice.last, last.isWhitespace {
            cutSlice = cutSlice.dropLast()
        }
        return (String(cutSlice) + "…", true)
    }
}

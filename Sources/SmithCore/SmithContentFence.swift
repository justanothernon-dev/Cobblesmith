import Foundation

/// Wraps untrusted external content inside an explicit boundary tag with HTML entity escaping.
public enum SmithContentFence {
    /// Escapes `&` first, then `<` and `>`, so the content can never close its own boundary tag.
    public static func wrap(_ text: String, tag: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return "<\(tag)>\n\(escaped)\n</\(tag)>"
    }
}

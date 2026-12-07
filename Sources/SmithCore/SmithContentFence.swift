import Foundation

/// Fences untrusted external text so a reader can tell quoted content from instructions.
public enum SmithContentFence {
    /// HTML-escapes `&`, `<`, and `>` so the text cannot close its own fence, then wraps it in `tag`.
    public static func wrap(_ text: String, tag: String) -> String {
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return "<\(tag)>\n\(escaped)\n</\(tag)>"
    }
}

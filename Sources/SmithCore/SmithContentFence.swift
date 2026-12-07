import Foundation

/// Wraps untrusted user-authored content inside an explicit XML/HTML-style boundary tag with HTML entity escaping.
public enum SmithContentFence {
    public static func wrap(_ text: String, tag: String) -> String {
        // Ampersands go first so the entities added for the brackets are not escaped again.
        let escaped = text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return "<\(tag)>\n\(escaped)\n</\(tag)>"
    }
}

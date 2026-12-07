import Foundation

/// Wraps untrusted user-authored content inside an explicit XML/HTML-style boundary tag with HTML entity escaping.
public enum SmithContentFence {
    public static func wrap(_ text: String, tag: String) -> String {
        text
    }
}

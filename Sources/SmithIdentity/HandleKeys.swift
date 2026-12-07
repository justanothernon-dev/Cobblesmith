import Foundation

/// Shared Handle classification and NANP/international lookup-key expansion.
public enum HandleKeys {
    public static func looksLikeHandle(_ raw: String) -> Bool {
        false
    }

    public static func keys(_ raw: String) -> [String] {
        []
    }

    public static func phoneDigits(_ raw: String) -> String? {
        nil
    }
}

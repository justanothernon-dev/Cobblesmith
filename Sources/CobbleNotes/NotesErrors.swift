import Foundation
import SmithCore

/// Domain-owned error constructors for `CobbleNotes`.
public enum NotesErrors {
    public static func invalidConfig(_ message: String) -> SmithError {
        SmithError(code: "invalid_config", message: message, exitCode: .usageError)
    }
}

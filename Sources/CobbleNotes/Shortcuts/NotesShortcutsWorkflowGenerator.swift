import Foundation
import SmithCore

/// Deterministic pure-Swift workflow plist generator for `Cobblesmith Notes Bridge` (`workflowVersion: 1`).
public enum NotesShortcutsWorkflowGenerator {
    public static func generateUnsignedPlistData() throws -> Data {
        throw SmithError(
            code: "unimplemented",
            message: "NotesShortcutsWorkflowGenerator not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}

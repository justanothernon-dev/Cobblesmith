import Foundation
import SmithCore

/// Warm host executor serializing `notes` **Write Lane** operations and shielding in-flight Apple Events / Shortcuts
/// and WAL readback from caller `Task.cancel()`.
public final class NotesSerialExecutor: Sendable {
    public init() {}

    public func runUncancelled<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        throw SmithError(code: "not_implemented", message: "NotesSerialExecutor.runUncancelled stub.")
    }
}

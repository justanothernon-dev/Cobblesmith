import Foundation
import SmithCore

/// Reaps disposable `cobble-ci-smoke-*` **Notes Folders** to `Recently Deleted` before and after live host smoke runs.
public struct NotesSmokeReaper: Sendable {
    public init() {}

    public static func validateSmokeName(_ candidate: String) throws {
        throw SmithError(code: "not_implemented", message: "NotesSmokeReaper.validateSmokeName stub.")
    }

    public func reapOrphanedSmokeFolders(
        serviceConfiguration: NotesServiceConfiguration,
        bridge: any NotesBridgeControlling
    ) throws -> [String] {
        throw SmithError(code: "not_implemented", message: "NotesSmokeReaper.reapOrphanedSmokeFolders stub.")
    }
}

import Foundation
import SmithCore

/// Pinned helper Shortcut manifest stored at `$HOME/.local/state/cobble/notes-shortcuts.json` (mode `0600`).
public struct NotesShortcutsManifest: Codable, Sendable, Equatable {
    public static let currentWorkflowVersion = 1
    public static let shortcutName = "Cobblesmith Notes Bridge"

    public var shortcutUUID: String
    public var workflowVersion: Int
    public var installedAt: String

    public init(
        shortcutUUID: String,
        workflowVersion: Int = Self.currentWorkflowVersion,
        installedAt: String
    ) {
        self.shortcutUUID = shortcutUUID
        self.workflowVersion = workflowVersion
        self.installedAt = installedAt
    }
}

/// Mode-`0600` manifest store for `notes-shortcuts.json`.
public struct NotesShortcutsManifestStore: Sendable {
    public let manifestURL: URL

    public init(manifestURL: URL? = nil, homeDirectoryURL: URL = SmithPaths.homeDirectoryURL()) {
        self.manifestURL = manifestURL ?? homeDirectoryURL
            .appendingPathComponent(".local/state/cobble/notes-shortcuts.json", isDirectory: false)
    }

    public func exists() -> Bool {
        FileManager.default.fileExists(atPath: manifestURL.path)
    }

    public func loadVerified(installedShortcuts _: [InstalledShortcutInfo]) throws -> NotesShortcutsManifest {
        throw SmithError(
            code: "unimplemented",
            message: "NotesShortcutsManifestStore not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func write(_: NotesShortcutsManifest) throws {
        throw SmithError(
            code: "unimplemented",
            message: "NotesShortcutsManifestStore not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }

    public func removeIfPresent() throws -> NotesShortcutsManifest? {
        throw SmithError(
            code: "unimplemented",
            message: "NotesShortcutsManifestStore not yet implemented.",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}

import Darwin
import Foundation
import SmithCore

/// Pinned helper Shortcut manifest stored at `$HOME/.local/state/cobble/notes-shortcuts.json` (mode `0600`).
public struct NotesShortcutsManifest: Codable, Sendable, Equatable {
    public static let currentWorkflowVersion = 2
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

    /// Reads the manifest from disk only: a regular `0600` file holding the current workflow version.
    public func load() throws -> NotesShortcutsManifest {
        var info = stat()
        guard lstat(manifestURL.path, &info) == 0 else {
            if errno == ENOENT { throw NotesErrors.shortcutNotInstalled }
            throw NotesErrors.shortcutInvalid("The helper Shortcut manifest could not be inspected.")
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw NotesErrors.shortcutInvalid("The helper Shortcut manifest must be a regular file.")
        }
        guard info.st_mode & 0o777 == 0o600 else {
            throw NotesErrors.shortcutInvalid("The helper Shortcut manifest must have mode 0600.")
        }
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(NotesShortcutsManifest.self, from: data),
              !manifest.shortcutUUID.isEmpty else {
            throw NotesErrors.shortcutInvalid("The helper Shortcut manifest is not valid JSON.")
        }
        guard manifest.workflowVersion == NotesShortcutsManifest.currentWorkflowVersion else {
            throw NotesErrors.shortcutInvalid("The helper Shortcut manifest records an older workflow version.")
        }
        return manifest
    }

    public func loadVerified(installedShortcuts: [InstalledShortcutInfo]) throws -> NotesShortcutsManifest {
        let manifest = try load()
        guard installedShortcuts.contains(where: {
            $0.uuid.caseInsensitiveCompare(manifest.shortcutUUID) == .orderedSame
        }) else {
            throw NotesErrors.shortcutInvalid("The recorded helper Shortcut is no longer installed in Shortcuts.")
        }
        return manifest
    }

    /// Stages a `0600` file via `O_EXCL` beside the manifest, syncs it, and renames it into place.
    public func write(_ manifest: NotesShortcutsManifest) throws {
        let failure = SmithError(
            code: "notes_shortcut_manifest_write_failed",
            message: "The helper Shortcut manifest could not be saved.",
            exitCode: .runtimeOrUncertainFailure, retrySafe: true
        )
        let directory = manifestURL.deletingLastPathComponent()
        let staged = directory.appendingPathComponent(".notes-shortcuts-\(UUID().uuidString).tmp")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(manifest),
              (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil
        else { throw failure }
        let descriptor = Darwin.open(staged.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw failure }
        let wroteAll: Bool = data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return true }
            return Darwin.write(descriptor, base, buffer.count) == buffer.count && fsync(descriptor) == 0
        }
        close(descriptor)
        guard wroteAll, fchmodat(AT_FDCWD, staged.path, 0o600, AT_SYMLINK_NOFOLLOW) == 0,
              rename(staged.path, manifestURL.path) == 0 else {
            try? FileManager.default.removeItem(at: staged)
            throw failure
        }
    }

    /// Removes the manifest, returning what it recorded when that was still readable.
    public func removeIfPresent() throws -> NotesShortcutsManifest? {
        var info = stat()
        guard lstat(manifestURL.path, &info) == 0 else { return nil }
        let manifest = try? load()
        do {
            try FileManager.default.removeItem(at: manifestURL)
        } catch {
            throw SmithError(
                code: "notes_shortcut_manifest_remove_failed",
                message: "The helper Shortcut manifest could not be removed.",
                exitCode: .runtimeOrUncertainFailure, retrySafe: true
            )
        }
        return manifest
    }
}

extension NotesErrors {
    static var shortcutNotInstalled: SmithError {
        SmithError(
            code: "notes_shortcut_not_installed",
            message: "This command needs the opt-in \(NotesShortcutsManifest.shortcutName) helper Shortcut.",
            exitCode: .permissionOrGuardBlocked,
            hint: "Install it once from an interactive terminal.",
            nextCommand: "cobble notes shortcuts install"
        )
    }

    static func shortcutInvalid(_ detail: String) -> SmithError {
        SmithError(
            code: "notes_shortcut_invalid", message: detail, exitCode: .permissionOrGuardBlocked,
            hint: "Reinstall the helper Shortcut from an interactive terminal.",
            nextCommand: "cobble notes shortcuts install"
        )
    }

    static func intentUnavailable(_ detail: String) -> SmithError {
        blocked("notes_intent_unavailable", detail)
    }

    /// The helper Shortcut found no single Note matching the title and body line it was given, and changed nothing.
    static var shortcutRefused: SmithError {
        SmithError(
            code: "notes_shortcut_refused",
            message: "The helper Shortcut could not single out this Note, so nothing was changed.",
            exitCode: .permissionOrGuardBlocked,
            hint: "Give the Note a unique title or a distinctive line of text, then retry."
        )
    }
}

import Foundation
import SmithCore

/// Installed Shortcut entry parsed from `/usr/bin/shortcuts list --show-identifiers`.
public struct InstalledShortcutInfo: Codable, Sendable, Equatable {
    public var name: String
    public var uuid: String

    public init(name: String, uuid: String) {
        self.name = name
        self.uuid = uuid
    }
}

/// Static `extract.actionsdata` inspection report for `Notes.app` on macOS 27+.
public struct NotesAppIntentsProbeResult: Codable, Sendable, Equatable {
    public var metadataPresent: Bool
    public var availableActions: [String]
    public var missingRequirements: [String]

    public init(
        metadataPresent: Bool,
        availableActions: [String] = [],
        missingRequirements: [String] = []
    ) {
        self.metadataPresent = metadataPresent
        self.availableActions = availableActions
        self.missingRequirements = missingRequirements
    }
}

/// Operations gated by `NotesAppIntentsProbe`.
public enum NotesRichOperation: String, CaseIterable, Sendable {
    case createMarkdown
    case append
    case appendMarkdown
    case appendSection
    case pin
    case attach
    case checklistAdd
    case tableCreate
    case tagAdd
    case tagRemove
    case linkAdd
    case exportPDF
}

/// Result row emitted by `cobble notes export-pdf <id>`.
public struct NotesPDFExportReceipt: Codable, Sendable, Equatable {
    public var id: String
    public var account: String
    public var title: String
    public var path: String
    public var bytesWritten: Int

    public init(id: String, account: String, title: String, path: String, bytesWritten: Int) {
        self.id = id
        self.account = account
        self.title = title
        self.path = path
        self.bytesWritten = bytesWritten
    }
}

/// Flat singleton response for `cobble notes shortcuts status`.
public struct NotesShortcutsStatusReport: Codable, Sendable, Equatable {
    public var installed: Bool
    public var shortcutName: String
    public var shortcutUUID: String?
    public var workflowVersion: Int?
    public var installedAt: String?
    public var manifestValid: Bool
    public var metadataPresent: Bool
    public var availableActions: [String]
    public var missingRequirements: [String]

    public init(
        installed: Bool,
        shortcutName: String,
        shortcutUUID: String? = nil,
        workflowVersion: Int? = nil,
        installedAt: String? = nil,
        manifestValid: Bool,
        metadataPresent: Bool,
        availableActions: [String] = [],
        missingRequirements: [String] = []
    ) {
        self.installed = installed
        self.shortcutName = shortcutName
        self.shortcutUUID = shortcutUUID
        self.workflowVersion = workflowVersion
        self.installedAt = installedAt
        self.manifestValid = manifestValid
        self.metadataPresent = metadataPresent
        self.availableActions = availableActions
        self.missingRequirements = missingRequirements
    }
}

/// Flat singleton response for `cobble notes shortcuts install`.
public struct NotesShortcutsInstallReceipt: Codable, Sendable, Equatable {
    public var installed: Bool
    public var shortcutName: String
    public var shortcutUUID: String
    public var workflowVersion: Int
    public var installedAt: String
    public var manifestPath: String

    public init(
        installed: Bool,
        shortcutName: String,
        shortcutUUID: String,
        workflowVersion: Int,
        installedAt: String,
        manifestPath: String
    ) {
        self.installed = installed
        self.shortcutName = shortcutName
        self.shortcutUUID = shortcutUUID
        self.workflowVersion = workflowVersion
        self.installedAt = installedAt
        self.manifestPath = manifestPath
    }
}

/// Flat singleton response for `cobble notes shortcuts uninstall`.
public struct NotesShortcutsUninstallReceipt: Codable, Sendable, Equatable {
    public var removedManifest: Bool
    public var shortcutName: String
    public var shortcutUUID: String?
    public var manualCleanupHint: String

    public init(
        removedManifest: Bool,
        shortcutName: String,
        shortcutUUID: String? = nil,
        manualCleanupHint: String
    ) {
        self.removedManifest = removedManifest
        self.shortcutName = shortcutName
        self.shortcutUUID = shortcutUUID
        self.manualCleanupHint = manualCleanupHint
    }
}

/// Mockable seam for `/usr/bin/shortcuts` and `NSWorkspace` operations.
public protocol NotesShortcutsControlling: Sendable {
    func listInstalledShortcuts() async throws -> [InstalledShortcutInfo]
    func signWorkflow(unsignedURL: URL, signedURL: URL) async throws
    func openShortcutForImport(_ signedURL: URL) async throws
    func runShortcut(
        uuid: String,
        inputFiles: [URL],
        outputURL: URL,
        outputTypeUTI: String,
        timeoutMilliseconds: Int
    ) async throws
}

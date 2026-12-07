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
    case checklistState
    case tableCreate
    case tagAdd
    case tagRemove
    case linkAdd
    case exportPDF
}

/// Checklist state mutation requested on `cobble notes checklist <id> --item <target> --state <change>`.
public enum NotesChecklistStateChange: String, Codable, Sendable, CaseIterable {
    case check
    case uncheck
    case toggle
}

/// Parameters for `cobble notes append <id>`.
public struct NotesAppendRequest: Sendable, Equatable {
    public var id: String
    public var text: String
    public var markdown: Bool
    public var section: String?
    public var prepend: Bool
    public var ifRevision: String?
    public var dryRun: Bool

    public init(
        id: String,
        text: String,
        markdown: Bool = false,
        section: String? = nil,
        prepend: Bool = false,
        ifRevision: String? = nil,
        dryRun: Bool = false
    ) {
        self.id = id
        self.text = text
        self.markdown = markdown
        self.section = section
        self.prepend = prepend
        self.ifRevision = ifRevision
        self.dryRun = dryRun
    }
}

/// Parameters for `cobble notes pin <id>` and `cobble notes unpin <id>`.
public struct NotesPinRequest: Sendable, Equatable {
    public var id: String
    public var pinned: Bool
    public var ifRevision: String?
    public var dryRun: Bool

    public init(id: String, pinned: Bool, ifRevision: String? = nil, dryRun: Bool = false) {
        self.id = id
        self.pinned = pinned
        self.ifRevision = ifRevision
        self.dryRun = dryRun
    }
}

/// Parameters for `cobble notes attach <id> --file <path>`.
public struct NotesAttachRequest: Sendable, Equatable {
    public static let maxInlineBytes = 25 * 1_024 * 1_024

    public var id: String
    public var filePath: String?
    public var fileName: String?
    public var fileData: Data?
    public var ifRevision: String?
    public var dryRun: Bool

    public init(id: String, filePath: String, ifRevision: String? = nil, dryRun: Bool = false) {
        self.id = id
        self.filePath = filePath
        self.fileName = nil
        self.fileData = nil
        self.ifRevision = ifRevision
        self.dryRun = dryRun
    }

    public init(id: String, fileName: String, fileData: Data, ifRevision: String? = nil, dryRun: Bool = false) {
        self.id = id
        self.filePath = nil
        self.fileName = fileName
        self.fileData = fileData
        self.ifRevision = ifRevision
        self.dryRun = dryRun
    }
}

/// Parameters for `cobble notes checklist <id>`.
public struct NotesChecklistRequest: Sendable, Equatable {
    public var id: String
    public var addItems: [String]
    public var itemTarget: String?
    public var state: NotesChecklistStateChange?
    public var ifRevision: String?
    public var dryRun: Bool

    public init(
        id: String,
        addItems: [String] = [],
        itemTarget: String? = nil,
        state: NotesChecklistStateChange? = nil,
        ifRevision: String? = nil,
        dryRun: Bool = false
    ) {
        self.id = id
        self.addItems = addItems
        self.itemTarget = itemTarget
        self.state = state
        self.ifRevision = ifRevision
        self.dryRun = dryRun
    }
}

/// Parameters for `cobble notes table create <id>`.
public struct NotesTableCreateRequest: Sendable, Equatable {
    public var id: String
    public var csv: String
    public var name: String?
    public var ifRevision: String?
    public var dryRun: Bool

    public init(
        id: String,
        csv: String,
        name: String? = nil,
        ifRevision: String? = nil,
        dryRun: Bool = false
    ) {
        self.id = id
        self.csv = csv
        self.name = name
        self.ifRevision = ifRevision
        self.dryRun = dryRun
    }
}

/// Parameters for `cobble notes tag add|remove <id>`.
public struct NotesTagMutationRequest: Sendable, Equatable {
    public var id: String
    public var tags: [String]
    public var adding: Bool
    public var ifRevision: String?
    public var dryRun: Bool

    public init(
        id: String,
        tags: [String],
        adding: Bool,
        ifRevision: String? = nil,
        dryRun: Bool = false
    ) {
        self.id = id
        self.tags = tags
        self.adding = adding
        self.ifRevision = ifRevision
        self.dryRun = dryRun
    }
}

/// Parameters for `cobble notes link add <id> --target <note-id>`.
public struct NotesLinkAddRequest: Sendable, Equatable {
    public var id: String
    public var targetNoteId: String
    public var label: String?
    public var ifRevision: String?
    public var dryRun: Bool

    public init(
        id: String,
        targetNoteId: String,
        label: String? = nil,
        ifRevision: String? = nil,
        dryRun: Bool = false
    ) {
        self.id = id
        self.targetNoteId = targetNoteId
        self.label = label
        self.ifRevision = ifRevision
        self.dryRun = dryRun
    }
}

/// Parameters for `cobble notes export-pdf <id> --out <path>`.
public struct NotesExportPDFRequest: Sendable, Equatable {
    public var id: String
    public var outputPath: String
    public var overwrite: Bool

    public init(id: String, outputPath: String, overwrite: Bool = false) {
        self.id = id
        self.outputPath = outputPath
        self.overwrite = overwrite
    }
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

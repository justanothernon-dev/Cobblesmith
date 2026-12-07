import Foundation
import SmithCore

/// Coordinates opt-in UUID-pinned macOS 27 Shortcuts rich operations inside `NotesSerialExecutor` with
/// pre-/post-write `SmithSQLite` WAL readback and native-object preservation verification.
public struct NotesShortcutsBridge: Sendable {
    public static let defaultShortcutDeadlineMilliseconds = 20_000
    public static let defaultReadbackTimeoutMilliseconds = 2_000
    public static let requiredWriteLaneWaitMilliseconds = 25_000

    public let serviceConfiguration: NotesServiceConfiguration
    public let scriptingBridge: any NotesBridgeControlling
    public let launcher: any NotesAppLaunching
    public let controller: any NotesShortcutsControlling
    public let manifestStore: NotesShortcutsManifestStore
    public let probe: NotesAppIntentsProbe
    public let executor: NotesSerialExecutor
    public let clock: any NotesClock
    public let temporaryDirectoryURL: URL
    public let shortcutDeadlineMilliseconds: Int
    public let readbackTimeoutMilliseconds: Int

    public init(
        serviceConfiguration: NotesServiceConfiguration,
        scriptingBridge: any NotesBridgeControlling = LiveNotesBridgeController(),
        launcher: any NotesAppLaunching = LiveNotesAppLauncher(),
        controller: any NotesShortcutsControlling = LiveNotesShortcutsController(),
        manifestStore: NotesShortcutsManifestStore = NotesShortcutsManifestStore(),
        probe: NotesAppIntentsProbe = NotesAppIntentsProbe(),
        executor: NotesSerialExecutor = NotesSerialExecutor(),
        clock: any NotesClock = LiveNotesClock(),
        temporaryDirectoryURL: URL? = nil,
        shortcutDeadlineMilliseconds: Int = Self.defaultShortcutDeadlineMilliseconds,
        readbackTimeoutMilliseconds: Int = Self.defaultReadbackTimeoutMilliseconds
    ) {
        self.serviceConfiguration = serviceConfiguration
        self.scriptingBridge = scriptingBridge
        self.launcher = launcher
        self.controller = controller
        self.manifestStore = manifestStore
        self.probe = probe
        self.executor = executor
        self.clock = clock
        self.temporaryDirectoryURL = temporaryDirectoryURL ?? SmithPaths.homeDirectoryURL()
            .appendingPathComponent(".local/state/cobble/tmp", isDirectory: true)
        self.shortcutDeadlineMilliseconds = shortcutDeadlineMilliseconds
        self.readbackTimeoutMilliseconds = readbackTimeoutMilliseconds
    }

    public typealias WritePage = SmithPage<EmptyOutcomeExtras, NotesWriteReceipt>
    public typealias PDFPage = SmithPage<EmptyOutcomeExtras, NotesPDFExportReceipt>

    public func status() async -> NotesShortcutsStatusReport {
        let inspection = probe.inspect()
        let manifest = try? manifestStore.load()
        var manifestValid = false
        if manifest != nil, let installed = try? await controller.listInstalledShortcuts() {
            manifestValid = (try? manifestStore.loadVerified(installedShortcuts: installed)) != nil
        }
        return NotesShortcutsStatusReport(
            installed: manifestStore.exists(),
            shortcutName: NotesShortcutsManifest.shortcutName,
            shortcutUUID: manifest?.shortcutUUID,
            workflowVersion: manifest?.workflowVersion,
            installedAt: manifest?.installedAt,
            manifestValid: manifestValid,
            metadataPresent: inspection.metadataPresent,
            availableActions: inspection.availableActions,
            missingRequirements: inspection.missingRequirements
        )
    }

    public func install(
        callerInteractiveTTY: Bool,
        scopeRule: ScopeDomainRule?,
        pollTimeoutMilliseconds: Int = 30_000
    ) async throws -> NotesShortcutsInstallReceipt {
        guard scopeRule == nil else {
            throw SmithError.scopeDenied("Only the owner can install the helper Shortcut; unset the Scope Token.")
        }
        guard callerInteractiveTTY else {
            throw SmithError(
                code: "interactive_tty_required",
                message: "Installing the helper Shortcut needs an interactive terminal to confirm the import.",
                exitCode: .usageError
            )
        }
        let known = Set(try await controller.listInstalledShortcuts().map { $0.uuid.uppercased() })
        let workspace = temporaryDirectoryURL.appendingPathComponent("install-\(UUID().uuidString)", isDirectory: true)
        // Shortcuts names the import after the file, and reads it after the open call returns.
        let signed = workspace.appendingPathComponent(NotesShortcutsManifest.shortcutName + ".shortcut")
        let cleanup = SmithSignalCleanup.register { try? FileManager.default.removeItem(at: workspace) }
        defer {
            SmithSignalCleanup.unregister(cleanup)
            try? FileManager.default.removeItem(at: workspace)
        }
        do {
            let unsigned = workspace.appendingPathComponent("bridge.unsigned.shortcut")
            try FileManager.default.createDirectory(
                at: workspace, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            try NotesShortcutsWorkflowGenerator.generateUnsignedPlistData().write(to: unsigned)
            try await controller.signWorkflow(unsignedURL: unsigned, signedURL: signed)
        } catch {
            throw SmithError(
                code: "notes_shortcut_sign_failed", message: "The helper Shortcut could not be signed.",
                exitCode: .runtimeOrUncertainFailure, retrySafe: true
            )
        }
        try await controller.openShortcutForImport(signed)
        let uuid = try await importedShortcutUUID(excluding: known, timeoutMilliseconds: pollTimeoutMilliseconds)
        let manifest = NotesShortcutsManifest(
            shortcutUUID: uuid, installedAt: ISO8601DateFormatter().string(from: Date())
        )
        try manifestStore.write(manifest)
        return NotesShortcutsInstallReceipt(
            installed: true, shortcutName: NotesShortcutsManifest.shortcutName, shortcutUUID: uuid,
            workflowVersion: manifest.workflowVersion, installedAt: manifest.installedAt,
            manifestPath: manifestStore.manifestURL.path
        )
    }

    public func uninstall(scopeRule: ScopeDomainRule?) async throws -> NotesShortcutsUninstallReceipt {
        guard scopeRule == nil else {
            throw SmithError.scopeDenied("Only the owner can uninstall the helper Shortcut; unset the Scope Token.")
        }
        let existed = manifestStore.exists()
        let manifest = try manifestStore.removeIfPresent()
        return NotesShortcutsUninstallReceipt(
            removedManifest: existed, shortcutName: NotesShortcutsManifest.shortcutName,
            shortcutUUID: manifest?.shortcutUUID,
            manualCleanupHint: "Remove \(NotesShortcutsManifest.shortcutName) in Shortcuts.app if no longer needed."
        )
    }

    /// Waits for the import the person confirms in Shortcuts: a newly added Shortcut wins; once the wait
    /// runs out, one that already carried the name is accepted.
    private func importedShortcutUUID(excluding known: Set<String>, timeoutMilliseconds: Int) async throws -> String {
        let deadline = clock.nowMilliseconds() + timeoutMilliseconds
        var named: [InstalledShortcutInfo] = []
        while true {
            if let installed = try? await controller.listInstalledShortcuts() {
                named = installed.filter { $0.name == NotesShortcutsManifest.shortcutName }
                if let added = named.first(where: { !known.contains($0.uuid.uppercased()) }) { return added.uuid }
            }
            let remaining = deadline - clock.nowMilliseconds()
            if remaining <= 0 { break }
            try await clock.sleep(milliseconds: min(250, remaining))
        }
        if let existing = named.last { return existing.uuid }
        throw SmithError(
            code: "notes_shortcut_import_timeout",
            message: "\(NotesShortcutsManifest.shortcutName) did not appear in Shortcuts in time.",
            exitCode: .runtimeOrUncertainFailure, retrySafe: true,
            hint: "Confirm the import sheet in Shortcuts, then run the install again."
        )
    }
}

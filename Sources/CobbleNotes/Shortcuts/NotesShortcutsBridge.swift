import Foundation
import SmithCore

/// Production `NotesShortcutsControlling` implementation backed by `SmithSubprocess` and `NSWorkspace`.
public struct LiveNotesShortcutsController: NotesShortcutsControlling {
    public init() {}

    public func listInstalledShortcuts() async throws -> [InstalledShortcutInfo] {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }

    public func signWorkflow(unsignedURL _: URL, signedURL _: URL) async throws {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }

    public func openShortcutForImport(_: URL) async throws {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }

    public func runShortcut(
        uuid _: String,
        inputFiles _: [URL],
        outputURL _: URL,
        outputTypeUTI _: String,
        timeoutMilliseconds _: Int
    ) async throws {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }
}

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
        NotesShortcutsStatusReport(
            installed: false,
            shortcutName: NotesShortcutsManifest.shortcutName,
            manifestValid: false,
            metadataPresent: false
        )
    }

    public func install(
        callerInteractiveTTY _: Bool,
        scopeRule _: ScopeDomainRule?,
        pollTimeoutMilliseconds _: Int = 30_000
    ) async throws -> NotesShortcutsInstallReceipt {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }

    public func uninstall(scopeRule _: ScopeDomainRule?) async throws -> NotesShortcutsUninstallReceipt {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }

    public func createMarkdown(_: NotesCreateRequest) async throws -> WritePage {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }

    public func append(_: NotesAppendRequest) async throws -> WritePage {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }

    public func setPinned(_: NotesPinRequest) async throws -> WritePage {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }

    public func attach(_: NotesAttachRequest) async throws -> WritePage {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }

    public func checklist(_: NotesChecklistRequest) async throws -> WritePage {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }

    public func createTable(_: NotesTableCreateRequest) async throws -> WritePage {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }

    public func mutateTags(_: NotesTagMutationRequest) async throws -> WritePage {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }

    public func addLink(_: NotesLinkAddRequest) async throws -> WritePage {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }

    public func exportPDF(_: NotesExportPDFRequest) async throws -> PDFPage {
        throw SmithError(code: "unimplemented", message: "Unimplemented", exitCode: .runtimeOrUncertainFailure)
    }
}

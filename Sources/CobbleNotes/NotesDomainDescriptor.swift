import AppKit
import Foundation
import SmithCore
import Synchronization

/// Passive `notes` diagnostic payload emitted in `cobble doctor`.
public struct NotesDoctorDiagnostic: Codable, Sendable, Equatable {
    public let fullDiskAccess: String
    public let storePresent: Bool
    public let walMode: Bool
    public let shmPresent: Bool
    public let walBytes: Int64
    public let shortcutsBridgeInstalled: Bool
    public let availableActions: [String]

    public init(
        fullDiskAccess: String,
        storePresent: Bool,
        walMode: Bool,
        shmPresent: Bool,
        walBytes: Int64,
        shortcutsBridgeInstalled: Bool = false,
        availableActions: [String] = []
    ) {
        self.fullDiskAccess = fullDiskAccess
        self.storePresent = storePresent
        self.walMode = walMode
        self.shmPresent = shmPresent
        self.walBytes = walBytes
        self.shortcutsBridgeInstalled = shortcutsBridgeInstalled
        self.availableActions = availableActions
    }
}

/// Self-describing registration entry point for the native Apple Notes domain (`cobble notes`).
public enum CobbleNotesDomain {
    static let bundleIdentifier = "com.apple.Notes"

    public static var descriptor: DomainDescriptor {
        makeDescriptor()
    }

    public static func makeDescriptor(
        storeRootURL: URL? = nil,
        launchHiddenForAuthorization: (@Sendable () throws -> Void)? = nil,
        shortcutsManifestStore: NotesShortcutsManifestStore? = nil,
        intentsProbe: NotesAppIntentsProbe? = nil
    ) -> DomainDescriptor {
        // An injected store root is a fixture: it reports helper Shortcut state only when that is injected
        // too, never the live home's.
        let live = storeRootURL == nil
        let manifestStore = shortcutsManifestStore ?? (live ? NotesShortcutsManifestStore() : nil)
        let probe = intentsProbe ?? (live ? NotesAppIntentsProbe() : nil)
        return DomainDescriptor(
            id: "notes",
            writeLane: "notes",
            // A helper Shortcut run plus its readback outlasts the default queued-writer wait.
            writeLaneWaitMilliseconds: NotesShortcutsBridge.requiredWriteLaneWaitMilliseconds,
            capabilityLevels: ["r", "rw"],
            allowDirect: false,
            requiresScopedAccounts: false,
            inspectPermissions: { _, environment in [automationProbe(environment)] },
            authorizePermissions: { _, environment in
                let status = environment.automationAccess(bundleIdentifier: bundleIdentifier)
                let prompt = environment.isInteractiveTTY && (status == .notDetermined || status == .onDemand)
                if prompt {
                    try (launchHiddenForAuthorization ?? launchNotesHidden)()
                    _ = environment.requestAutomationAccess(bundleIdentifier: bundleIdentifier)
                }
                return [DomainAuthorizeOutcome(promptedKey: "notesAutomation", wasPrompted: prompt)]
            },
            validateConfig: { try NotesConfiguration.validate($0, url: $1) },
            inspectDiagnosticsWithView: { mode, environment, _ in
                let access = environment.inspectSnapshot(executionMode: mode).permissions.fullDiskAccess
                let diagnostic = diagnose(
                    storeRootURL: storeRootURL ?? NotesStoreLocator.defaultStoreRootURL(),
                    fullDiskAccess: access,
                    // Read from disk only: the manifest file and Notes' metadata, never the Shortcuts tool.
                    shortcutsBridgeInstalled: manifestStore.map { (try? $0.load()) != nil } ?? false,
                    availableActions: probe?.inspect().availableActions ?? []
                )
                return [DomainDoctorDiagnostic(key: "notes", payload: try? JSONEncoder().encode(diagnostic))]
            }
        )
    }

    public static func register(in registry: DomainRegistry = .shared) {
        registry.register(descriptor)
    }

    /// Opens `Notes.app` in the background so interactive `cobble authorize` can raise its Automation prompt.
    @Sendable private static func launchNotesHidden() throws {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        let opened = Mutex(false)
        let signal = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Notes.app"),
                                           configuration: configuration) { app, _ in
            opened.withLock { $0 = app != nil }
            signal.signal()
        }
        guard signal.wait(timeout: .now() + 5) == .success, opened.withLock({ $0 }) else {
            throw NotesErrors.storeNotReady("Notes could not be launched in the background.")
        }
    }

    private static func automationProbe(_ environment: any SystemEnvironment) -> DomainPermissionProbe {
        let status = environment.automationAccess(bundleIdentifier: bundleIdentifier)
        let remediations = status == .denied
            ? ["Allow Notes in System Settings > Privacy & Security > Automation > Cobblesmith > Notes."]
            : []
        return DomainPermissionProbe(
            key: "notesAutomation",
            status: status.rawValue,
            isHealthy: status == .granted || status == .onDemand,
            doctorRemediations: remediations
        )
    }

    /// Reads file metadata and the 20-byte database header only; SQLite is never opened.
    private static func diagnose(
        storeRootURL: URL, fullDiskAccess: TCCGrantState, shortcutsBridgeInstalled: Bool, availableActions: [String]
    ) -> NotesDoctorDiagnostic {
        // Touching another app's Group Container without Full Disk Access can raise a macOS privacy prompt.
        guard fullDiskAccess == .granted else {
            return NotesDoctorDiagnostic(
                fullDiskAccess: fullDiskAccess.rawValue,
                storePresent: false, walMode: false, shmPresent: false, walBytes: 0,
                shortcutsBridgeInstalled: shortcutsBridgeInstalled, availableActions: availableActions
            )
        }
        let files = FileManager.default
        let store = storeRootURL.appendingPathComponent("NoteStore.sqlite")
        let wal = try? files.attributesOfItem(atPath: store.path + "-wal")
        return NotesDoctorDiagnostic(
            fullDiskAccess: fullDiskAccess.rawValue,
            storePresent: files.fileExists(atPath: store.path),
            walMode: isWALMode(store),
            shmPresent: files.fileExists(atPath: store.path + "-shm"),
            walBytes: (wal?[.size] as? NSNumber)?.int64Value ?? 0,
            shortcutsBridgeInstalled: shortcutsBridgeInstalled, availableActions: availableActions
        )
    }

    private static func isWALMode(_ store: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: store) else { return false }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 20), header.count == 20 else { return false }
        // Bytes 18 and 19 are the file-format write and read versions; 2 means WAL.
        return header[18] == 2 && header[19] == 2
    }
}

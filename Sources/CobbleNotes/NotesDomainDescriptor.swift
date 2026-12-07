import CNotesScriptingBridge
import Foundation
import SmithCore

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
    public static var descriptor: DomainDescriptor {
        makeDescriptor(storeRootURL: nil)
    }

    public static func makeDescriptor(storeRootURL: URL? = nil) -> DomainDescriptor {
        _ = CNSBScriptingBridgeStubVersion()
        return DomainDescriptor(
            id: "notes_stub",
            writeLane: nil,
            capabilityLevels: [],
            allowDirect: true
        )
    }

    public static func register(in registry: DomainRegistry = .shared) {
        // Red-phase stub.
    }
}

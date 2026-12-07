import CobbleNotes
import Foundation
import SmithCore
import SmithTestSupport
import Synchronization
import Testing

extension NotesWriteCoordinatorUnitTests {
    func assertAsyncSmithError(
        _ code: String,
        exit: SmithExitCode,
        _ operation: () async throws -> Void
    ) async {
        do {
            try await operation()
            Issue.record("Expected SmithError(\(code)), but succeeded")
        } catch let error as SmithError {
            #expect(error.code == code)
            #expect(error.exitCode == exit)
        } catch {
            Issue.record("Expected SmithError(\(code)), got \(error)")
        }
    }
}

final class WriteTestHarness {
    let rootURL: URL
    var store: SyntheticNotesSQLiteStore?
    let launcher: MockNotesAppLauncher
    let bridge: MockNotesBridge
    let serviceConfig: NotesServiceConfiguration
    let coordinator: NotesWriteCoordinator

    init(cleanQuitBeforeStart: Bool = false) throws {
        let shortId = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
        rootURL = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-nw-\(shortId)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)

        let seeded = try Self.seedWriteStore(in: rootURL)
        let cfg = try Self.makeNotesConfig(in: rootURL)
        let runningFlag = Mutex(!cleanQuitBeforeStart)

        let mockLauncher = MockNotesAppLauncher()
        let mockBridge = MockNotesBridge(rootURL: rootURL)
        self.launcher = mockLauncher
        self.bridge = mockBridge

        if cleanQuitBeforeStart {
            seeded.closeCleanlyCheckpointingWAL()
            try? FileManager.default.removeItem(at: rootURL.appendingPathComponent("NoteStore.sqlite-shm"))
            self.store = nil
        } else {
            self.store = seeded
            mockBridge.activeStore = seeded
        }

        let env = Self.makeGrantedEnv()
        serviceConfig = NotesServiceConfiguration(
            storeRootURL: rootURL,
            config: cfg,
            environment: env,
            isNotesAppRunning: { runningFlag.withLock { $0 } }
        )
        coordinator = NotesWriteCoordinator(
            serviceConfiguration: serviceConfig,
            bridge: mockBridge,
            launcher: mockLauncher,
            readbackTimeoutMilliseconds: 80
        )

        if cleanQuitBeforeStart {
            let targetRoot = rootURL
            mockLauncher.onEnsureReady = { [weak self] in
                runningFlag.withLock { $0 = true }
                if let reopened = try? SyntheticNotesSQLiteStore.reopenExistingWAL(rootURL: targetRoot) {
                    self?.store = reopened
                    mockBridge.activeStore = reopened
                }
            }
        }
    }

    private static func makeGrantedEnv() -> FixtureSystemEnvironment {
        let snapshot = SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: [],
            permissions: PermissionSummary(
                fullDiskAccess: .granted,
                automation: .granted,
                extra: ["notesAutomation": "granted"]
            ),
            phoneNumberMetadataReady: true,
            bundledSkills: []
        )
        return FixtureSystemEnvironment(snapshot: snapshot, isInteractiveTTY: false)
    }

    func cleanup() {
        store?.closeCleanlyCheckpointingWAL()
        store = nil
        try? FileManager.default.removeItem(at: rootURL)
    }

    private static func makeNotesConfig(in dir: URL) throws -> SmithConfig {
        let cfgURL = dir.appendingPathComponent("config.json")
        let json = """
        {"notes":{"accounts":[
          {"alias":"work","accountId":"\(NotesWriteCoordinatorUnitTests.workAcctUUID)"},
          {"alias":"personal","accountId":"\(NotesWriteCoordinatorUnitTests.personalAcctUUID)"}
        ]}}
        """
        try Data(json.utf8).write(to: cfgURL)
        let registry = DomainRegistry(descriptors: [CobbleNotesDomain.descriptor])
        return try SmithConfigLoader.load(from: cfgURL, registry: registry)
    }

    private static func seedWriteStore(in root: URL) throws -> SyntheticNotesSQLiteStore {
        let store = try SyntheticNotesSQLiteStore(rootURL: root, walMode: true)
        let insertAcct = """
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNTTYPE, ZNAME)
        VALUES (?, 14, 1, ?, ?, ?);
        """
        try store.bindInsert(insertAcct, bindings: [1, NotesWriteCoordinatorUnitTests.workAcctUUID, 1, "Work iCloud"])
        try store.bindInsert(insertAcct, bindings: [2, NotesWriteCoordinatorUnitTests.personalAcctUUID, 3, "On My Mac"])

        let insertFolder = """
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZFOLDERTYPE, ZTITLE2, ZACCOUNT8)
        VALUES (?, 15, 1, ?, ?, ?, ?);
        """
        try store.bindInsert(
            insertFolder, bindings: [10, NotesWriteCoordinatorUnitTests.engFolderUUID, 0, "Engineering", 1]
        )
        try store.bindInsert(
            insertFolder, bindings: [11, NotesWriteCoordinatorUnitTests.trashFolderUUID, 1, "Recently Deleted", 1]
        )
        try store.bindInsert(
            insertFolder, bindings: [12, NotesWriteCoordinatorUnitTests.dupWorkFolderUUID, 0, "SharedName", 1]
        )
        try store.bindInsert(
            insertFolder, bindings: [13, NotesWriteCoordinatorUnitTests.dupPersonalFolderUUID, 0, "SharedName", 2]
        )
        try store.bindInsert(
            insertFolder, bindings: [14, NotesWriteCoordinatorUnitTests.smokeFolderUUID, 0, "cobble-ci-smoke-orphan", 2]
        )
        try seedWriteNotes(in: store)
        return store
    }

    private static func seedWriteNotes(in store: SyntheticNotesSQLiteStore) throws {
        let plainZData = try NotesProtobufFixtures.encodeNoteZData([SyntheticNoteRun(text: "Plain Title\nPlain body")])
        let richZData = try NotesProtobufFixtures.encodeNoteZData([
            SyntheticNoteRun(text: "Rich Title\n", styleType: 0),
            SyntheticNoteRun(text: "Task item\n", styleType: 103, checked: false)
        ])
        let insertData = "INSERT INTO ZICNOTEDATA (Z_PK, Z_ENT, Z_OPT, ZNOTE, ZDATA) VALUES (?, 19, 1, ?, ?);"
        try store.bindInsert(insertData, bindings: [210, 110, plainZData])
        try store.bindInsert(insertData, bindings: [211, 111, richZData])
        try store.bindInsert(insertData, bindings: [212, 112, plainZData])
        try store.bindInsert(insertData, bindings: [213, 113, Data([0xAA])])
        try store.bindInsert(insertData, bindings: [214, 114, plainZData])

        let insertNote = """
        INSERT INTO ZICCLOUDSYNCINGOBJECT
        (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT7, ZFOLDER, ZNOTEDATA, ZTITLE1, ZSNIPPET,
         ZCREATIONDATE3, ZMODIFICATIONDATE1, ZISPASSWORDPROTECTED, ZSERVERSHAREDATA)
        VALUES (?, 12, 1, ?, 1, ?, ?, ?, 'Body', 780_000_000.0, 780_000_000.0, ?, ?);
        """
        try store.bindInsert(
            insertNote, bindings: [110, NotesWriteCoordinatorUnitTests.plainNoteUUID, 10, 210, "Plain Title", 0, nil]
        )
        try store.bindInsert(
            insertNote, bindings: [111, NotesWriteCoordinatorUnitTests.richNoteUUID, 10, 211, "Rich Title", 0, nil]
        )
        try store.bindInsert(
            insertNote,
            bindings: [112, NotesWriteCoordinatorUnitTests.sharedNoteUUID, 10, 212, "Shared", 0, Data([0x01])]
        )
        try store.bindInsert(
            insertNote, bindings: [113, NotesWriteCoordinatorUnitTests.lockedNoteUUID, 10, 213, "Locked", 1, nil]
        )
        try store.bindInsert(
            insertNote, bindings: [114, NotesWriteCoordinatorUnitTests.trashedNoteUUID, 11, 214, "Trashed", 0, nil]
        )
    }
}

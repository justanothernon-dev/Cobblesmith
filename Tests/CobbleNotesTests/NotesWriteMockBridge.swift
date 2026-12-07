import CobbleNotes
import Foundation
import SmithCore
import SmithTestSupport
import Synchronization

final class MockNotesAppLauncher: NotesAppLaunching, @unchecked Sendable {
    private let lock = NSLock()
    private var readyCalls = 0
    private var authCalls = 0
    var onEnsureReady: (() -> Void)?

    var ensureReadyCalls: Int {
        lock.withLock { readyCalls }
    }

    var authLaunchCalls: Int {
        lock.withLock { authCalls }
    }

    func ensureReadyForWrite(storeRootURL: URL, environment: any SystemEnvironment) async throws {
        let callback: (() -> Void)? = lock.withLock {
            readyCalls += 1
            return onEnsureReady
        }
        callback?()
    }

    func launchHiddenForAuthorization() throws {
        lock.withLock { authCalls += 1 }
    }

    static func makeAutomationEnv(initial: TCCGrantState, afterPrompt: TCCGrantState) -> FixtureSystemEnvironment {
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
                extra: ["notesAutomation": initial.rawValue]
            ),
            phoneNumberMetadataReady: true,
            bundledSkills: []
        )
        return FixtureSystemEnvironment(
            snapshot: snapshot,
            isInteractiveTTY: true,
            afterPromptValues: ["notesAutomation": afterPrompt.rawValue]
        )
    }
}

final class MockNotesBridge: NotesBridgeControlling, @unchecked Sendable {
    private let lock = NSLock()
    let rootURL: URL
    weak var activeStore: SyntheticNotesSQLiteStore?
    private var calls = 0
    private var createdHTML: String?
    var forcedError: NotesBridgeError?

    init(rootURL: URL) {
        self.rootURL = rootURL
    }

    var callCount: Int { lock.withLock { calls } }
    var lastCreatedHTML: String? { lock.withLock { createdHTML } }

    private func recordCallAndCheckForcedError() throws {
        try lock.withLock {
            calls += 1
            if let forcedError { throw forcedError }
        }
    }

    private func primaryKey(from coreDataID: String) -> Int? {
        guard let pIdx = coreDataID.range(of: "/p", options: .backwards) else { return nil }
        return Int(coreDataID[pIdx.upperBound...])
    }

    func createNote(containerCoreDataID: String, isFolder: Bool, htmlBody: String) throws -> String {
        try recordCallAndCheckForcedError()
        lock.withLock { createdHTML = htmlBody }
        let folderPK = isFolder ? (primaryKey(from: containerCoreDataID) ?? 10) : 10
        if let store = activeStore {
            let zdata = try NotesProtobufFixtures.encodeNoteZData([
                SyntheticNoteRun(text: "Release Checklist\nVerify installer")
            ])
            try store.bindInsert(
                "INSERT INTO ZICNOTEDATA (Z_PK, Z_ENT, Z_OPT, ZNOTE, ZDATA) VALUES (250, 19, 1, 150, ?);",
                bindings: [zdata]
            )
            let sql = """
            INSERT INTO ZICCLOUDSYNCINGOBJECT
            (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT7, ZFOLDER, ZNOTEDATA, ZTITLE1, ZSNIPPET,
             ZCREATIONDATE3, ZMODIFICATIONDATE1, ZISPASSWORDPROTECTED)
            VALUES (150, 12, 1, ?, 1, ?, 250, 'Release Checklist', 'Verify installer', 780_001_000.0, 780_001_000.0, 0);
            """
            try store.bindInsert(sql, bindings: [NotesWriteCoordinatorUnitTests.createdNoteUUID, folderPK])
        }
        return "x-coredata://\(SyntheticNotesSQLiteStore.storeUUID)/ICNote/p150"
    }

    func updateNote(noteCoreDataID: String, newTitle: String?, htmlBody: String?) throws {
        try recordCallAndCheckForcedError()
        guard let notePK = primaryKey(from: noteCoreDataID), let store = activeStore else { return }
        let title = newTitle ?? "Release Checklist"
        let zdata = try NotesProtobufFixtures.encodeNoteZData([SyntheticNoteRun(text: "\(title)\nUpdated")])
        try store.bindInsert(
            "UPDATE ZICNOTEDATA SET Z_OPT = Z_OPT + 1, ZDATA = ? WHERE ZNOTE = ?;",
            bindings: [zdata, notePK]
        )
        try store.bindInsert("""
        UPDATE ZICCLOUDSYNCINGOBJECT
        SET Z_OPT = Z_OPT + 1, ZTITLE1 = ?, ZMODIFICATIONDATE1 = ZMODIFICATIONDATE1 + 10
        WHERE Z_PK = ?;
        """, bindings: [title, notePK])
    }

    func moveNote(noteCoreDataID: String, destinationFolderCoreDataID: String) throws {
        try recordCallAndCheckForcedError()
        guard let notePK = primaryKey(from: noteCoreDataID),
              let destPK = primaryKey(from: destinationFolderCoreDataID),
              let store = activeStore else { return }
        try store.bindInsert(
            "UPDATE ZICCLOUDSYNCINGOBJECT SET Z_OPT = Z_OPT + 1, ZFOLDER = ? WHERE Z_PK = ?;",
            bindings: [destPK, notePK]
        )
    }

    func trashNote(noteCoreDataID: String) throws {
        try recordCallAndCheckForcedError()
        guard let notePK = primaryKey(from: noteCoreDataID), let store = activeStore else { return }
        try store.bindInsert(
            "UPDATE ZICCLOUDSYNCINGOBJECT SET Z_OPT = Z_OPT + 1, ZFOLDER = 11 WHERE Z_PK = ?;",
            bindings: [notePK]
        )
    }

    func createFolder(parentCoreDataID: String, parentIsFolder: Bool, name: String) throws -> String {
        try recordCallAndCheckForcedError()
        let parentPK: Int? = parentIsFolder ? primaryKey(from: parentCoreDataID) : nil
        if let store = activeStore {
            try store.bindInsert("""
            INSERT INTO ZICCLOUDSYNCINGOBJECT
            (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZFOLDERTYPE, ZTITLE2, ZACCOUNT8, ZPARENT)
            VALUES (45, 15, 1, 'F5000000-0000-4000-8000-000000000045', 0, ?, 1, ?);
            """, bindings: [name, parentPK])
        }
        return "x-coredata://\(SyntheticNotesSQLiteStore.storeUUID)/ICFolder/p45"
    }

    func renameFolder(folderCoreDataID: String, newName: String) throws {
        try recordCallAndCheckForcedError()
        guard let folderPK = primaryKey(from: folderCoreDataID), let store = activeStore else { return }
        try store.bindInsert(
            "UPDATE ZICCLOUDSYNCINGOBJECT SET Z_OPT = Z_OPT + 1, ZTITLE2 = ? WHERE Z_PK = ?;",
            bindings: [newName, folderPK]
        )
    }

    func trashFolder(folderCoreDataID: String) throws {
        try recordCallAndCheckForcedError()
        guard let folderPK = primaryKey(from: folderCoreDataID), let store = activeStore else { return }
        try store.bindInsert(
            "UPDATE ZICCLOUDSYNCINGOBJECT SET Z_OPT = Z_OPT + 1, ZMARKEDFORDELETION = 1 WHERE Z_PK = ?;",
            bindings: [folderPK]
        )
    }
}

final class ExecutionOrderTracker: Sendable {
    private let items = Mutex<[String]>([])

    var events: [String] { items.withLock { $0 } }

    func record(_ event: String) {
        items.withLock { $0.append(event) }
    }

    func waitUntilContains(_ target: String) async throws {
        for _ in 0..<200 {
            if events.contains(target) { return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

final class AsyncGate: Sendable {
    private let opened = Mutex(false)

    func open() {
        opened.withLock { $0 = true }
    }

    func wait() async {
        while !opened.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

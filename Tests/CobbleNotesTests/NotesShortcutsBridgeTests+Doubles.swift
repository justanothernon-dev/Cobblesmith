import CobbleNotes
import Foundation
import SmithCore
import SmithTestSupport
import Synchronization
import Testing

final class MockShortcutsController: NotesShortcutsControlling, @unchecked Sendable {
    private let lock = NSLock()
    var installed: [InstalledShortcutInfo] = []
    var shouldFailSigning = false
    var openedURLs: [URL] = []
    var runCount = 0
    var lastUUID: String?
    var lastRequestJSON: [String: String] = [:]
    var lastOutputTypeUTI: String?
    var onOpenForImport: (() -> Void)?
    var onRun: ((_ request: [String: String], _ inputFiles: [URL], _ outputURL: URL, _ uti: String) throws -> Void)?

    func listInstalledShortcuts() async throws -> [InstalledShortcutInfo] {
        lock.withLock { installed }
    }

    func signWorkflow(unsignedURL: URL, signedURL: URL) async throws {
        if lock.withLock({ shouldFailSigning }) {
            throw SmithError(
                code: "notes_shortcut_sign_failed",
                message: "Mock shortcuts sign failed.",
                exitCode: .runtimeOrUncertainFailure,
                retrySafe: true
            )
        }
        let data = try Data(contentsOf: unsignedURL)
        try data.write(to: signedURL)
    }

    func openShortcutForImport(_ signedURL: URL) async throws {
        let callback = lock.withLock { () -> (() -> Void)? in
            openedURLs.append(signedURL)
            return onOpenForImport
        }
        callback?()
    }

    func runShortcut(
        uuid: String,
        inputFiles: [URL],
        outputURL: URL,
        outputTypeUTI: String,
        timeoutMilliseconds _: Int
    ) async throws {
        guard let first = inputFiles.first else {
            throw SmithError(code: "missing_input", message: "Missing request JSON", exitCode: .usageError)
        }
        let raw = try Data(contentsOf: first)
        let parsed = (try? JSONSerialization.jsonObject(with: raw) as? [String: String]) ?? [:]
        let handler = lock.withLock { () -> ((
            [String: String], [URL], URL, String
        ) throws -> Void)? in
            runCount += 1
            lastUUID = uuid
            lastRequestJSON = parsed
            lastOutputTypeUTI = outputTypeUTI
            return onRun
        }
        if let handler {
            try handler(parsed, inputFiles, outputURL, outputTypeUTI)
        } else {
            try Data("COBBLE_NOTES_BRIDGE_V1_OK".utf8).write(to: outputURL)
        }
    }
}

final class ShortcutsTestHarness {
    static let shortcutUUID = "928BFBAB-C9B0-4F94-A3F3-9D0FB8D0A7E5"
    static let existingAttUUID = "C9000000-0000-4000-8000-000000000001"
    static let existingChecklistUUID = "D9000000-0000-4000-8000-000000000001"
    static let peerWorkNoteUUID = "B1000000-0000-4000-8000-000000000021"
    static let personalNoteUUID = "B2000000-0000-4000-8000-000000000099"
    static let dupChecklistNoteUUID = "B1000000-0000-4000-8000-000000000022"

    let writeHarness: WriteTestHarness
    let controller = MockShortcutsController()
    let manifestURL: URL
    let metadataURL: URL
    let tempDirURL: URL

    init(installValidManifest: Bool = true, checklistStateSupported: Bool = false) throws {
        writeHarness = try WriteTestHarness()
        let root = writeHarness.rootURL
        manifestURL = root.appendingPathComponent("state/notes-shortcuts.json")
        metadataURL = root.appendingPathComponent("extract.actionsdata")
        tempDirURL = root.appendingPathComponent("state/tmp", isDirectory: true)
        try FileManager.default.createDirectory(
            at: manifestURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: tempDirURL, withIntermediateDirectories: true)

        try Self.writeFullMetadataFixture(to: metadataURL)
        try Self.seedExtraRichNotes(in: try #require(writeHarness.store))

        if installValidManifest {
            controller.installed = [
                InstalledShortcutInfo(name: NotesShortcutsManifest.shortcutName, uuid: Self.shortcutUUID)
            ]
            try Self.writeRawManifest(to: manifestURL, mode: 0o600, uuid: Self.shortcutUUID)
        }
        _ = checklistStateSupported
    }

    func makeBridge(
        scopeRule: ScopeDomainRule? = nil,
        checklistStateSupported: Bool = false,
        customMetadataURL: URL? = nil
    ) -> NotesShortcutsBridge {
        let cfg = NotesServiceConfiguration(
            storeRootURL: writeHarness.rootURL,
            config: writeHarness.serviceConfig.config,
            scopeRule: scopeRule,
            environment: writeHarness.serviceConfig.environment,
            isNotesAppRunning: { true }
        )
        return NotesShortcutsBridge(
            serviceConfiguration: cfg,
            scriptingBridge: writeHarness.bridge,
            launcher: writeHarness.launcher,
            controller: controller,
            manifestStore: NotesShortcutsManifestStore(manifestURL: manifestURL),
            probe: NotesAppIntentsProbe(
                metadataURL: customMetadataURL ?? metadataURL,
                checklistStateSupportedInBridge: checklistStateSupported
            ),
            temporaryDirectoryURL: tempDirURL,
            shortcutDeadlineMilliseconds: 500,
            readbackTimeoutMilliseconds: 120
        )
    }

    func cleanup() {
        writeHarness.cleanup()
    }

    static func writeRawManifest(to url: URL, mode: Int, uuid: String) throws {
        let json = """
        {"shortcutUUID":"\(uuid)","workflowVersion":1,"installedAt":"2026-12-07T18:00:00Z"}
        """
        try Data(json.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    static func writeFullMetadataFixture(to url: URL, omitParameter: String? = nil) throws {
        func params(_ names: [String]) -> [[String: String]] {
            names.filter { $0 != omitParameter }.map { ["name": $0] }
        }
        let actions: [String: Any] = [
            "CreateNoteLinkAction": ["isDiscoverable": true, "parameters": params([
                "name", "contents", "folder", "interpretAsMarkdown"
            ])],
            "AppendToNoteLinkAction": ["isDiscoverable": true, "parameters": params([
                "operation", "entity", "text", "section", "interpretAsMarkdown"
            ])],
            "PinNotesLinkAction": ["isDiscoverable": true, "parameters": params(["operation", "entities"])],
            "UpdateNoteIntent": ["isDiscoverable": true, "parameters": params(["isPinned", "folder", "target"])],
            "AddFileAttachmentLinkAction": ["isDiscoverable": true, "parameters": params(["name", "file", "note"])],
            "CreateChecklistItemLinkAction": ["isDiscoverable": true, "parameters": params(["name", "noteEntity"])],
            "SetChecklistItemCheckedLinkActionv2": ["isDiscoverable": true, "parameters": params([
                "changeOperation", "entities", "note"
            ])],
            "CreateTableLinkAction": ["isDiscoverable": true, "parameters": params(["name", "csvString", "note"])],
            "CreateTagLinkAction": ["isDiscoverable": true, "parameters": params(["name"])],
            "AddTagsToNotesLinkAction": ["isDiscoverable": true, "parameters": params(["notes", "tags"])],
            "RemoveTagsFromNotesLinkAction": ["isDiscoverable": true, "parameters": params(["notes", "tags"])],
            "InsertNoteLinkLinkAction": ["isDiscoverable": true, "parameters": params([
                "linkedNote", "target", "useNoteTitleAsName"
            ])],
            "GenerateFallbackPDF": ["isDiscoverable": false, "parameters": params(["attachmentIdentifier"])]
        ]
        let data = try JSONSerialization.data(withJSONObject: ["actions": actions], options: [.sortedKeys])
        try data.write(to: url)
    }

    private static func seedExtraRichNotes(in store: SyntheticNotesSQLiteStore) throws {
        // Make richNoteUUID (pk 111) carry an existing file attachment + checklist + Plan heading.
        let richRuns: [SyntheticNoteRun] = [
            SyntheticNoteRun(text: "Rich Title\n", styleType: 0),
            SyntheticNoteRun(text: "distinctive rich scope phrase alpha\n## Plan\n", styleType: 1),
            SyntheticNoteRun(
                text: "Existing checklist\n",
                styleType: 103,
                checklistUUID: UUID(uuidString: existingChecklistUUID),
                checked: false
            ),
            SyntheticNoteRun(
                text: "\u{FFFC}\n",
                attachment: (id: existingAttUUID, uti: "public.plain-text")
            )
        ]
        let richData = try NotesProtobufFixtures.encodeNoteZData(richRuns)
        try store.bindInsert("UPDATE ZICNOTEDATA SET ZDATA = ? WHERE Z_PK = 211;", bindings: [richData])
        try store.bindInsert(
            """
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZTYPEUTI, ZNOTE, ZTITLE)
            VALUES (311, 5, 1, ?, 'public.plain-text', 111, 'keep.txt');
            """,
            bindings: [existingAttUUID]
        )

        // Peer work note (pk 121) + personal note (pk 122) + duplicate checklist note (pk 123).
        let peerData = try NotesProtobufFixtures.encodeNoteZData([
            SyntheticNoteRun(text: "Peer Spec\nPeer target scope words")
        ])
        let dupChkData = try NotesProtobufFixtures.encodeNoteZData([
            SyntheticNoteRun(text: "Dup List\nDup checklist scope\n"),
            SyntheticNoteRun(text: "Repeat item\n", styleType: 103, checked: false),
            SyntheticNoteRun(text: "Repeat item\n", styleType: 103, checked: false)
        ])
        let insertData = "INSERT INTO ZICNOTEDATA (Z_PK, Z_ENT, Z_OPT, ZNOTE, ZDATA) VALUES (?, 19, 1, ?, ?);"
        try store.bindInsert(insertData, bindings: [221, 121, peerData])
        try store.bindInsert(insertData, bindings: [222, 122, peerData])
        try store.bindInsert(insertData, bindings: [223, 123, dupChkData])

        let insertNote = """
        INSERT INTO ZICCLOUDSYNCINGOBJECT
        (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT7, ZFOLDER, ZNOTEDATA, ZTITLE1, ZSNIPPET,
         ZCREATIONDATE3, ZMODIFICATIONDATE1, ZISPASSWORDPROTECTED)
        VALUES (?, 12, 1, ?, ?, ?, ?, ?, 'Scope', 780_000_000.0, 780_000_000.0, 0);
        """
        try store.bindInsert(insertNote, bindings: [121, peerWorkNoteUUID, 1, 10, 221, "Peer Spec"])
        try store.bindInsert(insertNote, bindings: [122, personalNoteUUID, 2, 13, 222, "Personal Secret"])
        try store.bindInsert(insertNote, bindings: [123, dupChecklistNoteUUID, 1, 10, 223, "Dup List"])
    }
}

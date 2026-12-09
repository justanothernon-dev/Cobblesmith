import CobbleNotes
import CoreGraphics
import Foundation
import SmithCore
import SmithTestSupport
import SmithVision
import Testing

private struct InlineSeedIDs {
    let tagLive: String
    let tagOrphan: String
    let linkFound: String
    let linkMissing: String
}

extension NotesSQLiteReadAcceptanceTests {
    func makeTempDir(prefix: String) throws -> URL {
        let shortId = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
        let dir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cbl-\(prefix)-\(shortId)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func makeFixtureEnv(fda: TCCGrantState) -> FixtureSystemEnvironment {
        let snapshot = SystemSnapshot(
            bundleIdentifier: "dev.cobblesmith.Cobblesmith",
            appBundlePath: "/Applications/Cobblesmith.app",
            executionMode: .permissionHost,
            signatureKind: .localCertificate,
            signingIdentity: "Cobblesmith Local Code Signing",
            entitlements: [],
            permissions: PermissionSummary(fullDiskAccess: fda),
            phoneNumberMetadataReady: true,
            bundledSkills: []
        )
        return FixtureSystemEnvironment(snapshot: snapshot, isInteractiveTTY: false)
    }

    func loadNotesConfig(in dir: URL) throws -> SmithConfig {
        let cfgURL = dir.appendingPathComponent("config.json")
        let json = """
        {"notes":{"accounts":[
          {"alias":"work","accountId":"\(Self.workAcctUUID)"},
          {"alias":"personal","accountId":"\(Self.personalAcctUUID)"}
        ],"defaultAccount":"work"}}
        """
        try Data(json.utf8).write(to: cfgURL)
        let registry = DomainRegistry(descriptors: [CobbleNotesDomain.descriptor])
        return try SmithConfigLoader.load(from: cfgURL, registry: registry)
    }

    func makeService(
        storeRoot: URL,
        config: SmithConfig = .default,
        scopeRule: ScopeDomainRule? = nil,
        isNotesRunning: Bool = true
    ) -> NotesService {
        NotesService(NotesServiceConfiguration(
            storeRootURL: storeRoot,
            config: config,
            scopeRule: scopeRule,
            environment: makeFixtureEnv(fda: .granted),
            isNotesAppRunning: { isNotesRunning }
        ))
    }

    func assertSmithError(_ code: String, exit: SmithExitCode, _ operation: () throws -> Void) {
        do {
            try operation()
            Issue.record("Expected SmithError(\(code)), but succeeded")
        } catch let error as SmithError {
            #expect(error.code == code)
            #expect(error.exitCode == exit)
        } catch {
            Issue.record("Expected SmithError(\(code)), got \(error)")
        }
    }

    func seedMultiAccountFixture(in root: URL) throws -> SyntheticNotesSQLiteStore {
        let store = try SyntheticNotesSQLiteStore(rootURL: root, walMode: true)
        let insertAcct = """
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNTTYPE, ZNAME)
        VALUES (?, 14, 1, ?, ?, ?);
        """
        try store.bindInsert(insertAcct, bindings: [1, Self.workAcctUUID, 1, "Work iCloud"])
        try store.bindInsert(insertAcct, bindings: [2, Self.personalAcctUUID, 3, "On My Mac"])

        let insertFolder = """
        INSERT INTO ZICCLOUDSYNCINGOBJECT
        (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZFOLDERTYPE, ZTITLE2, ZACCOUNT8, ZSMARTFOLDERQUERYJSON)
        VALUES (?, 15, 1, ?, ?, ?, ?, ?);
        """
        try store.bindInsert(insertFolder, bindings: [10, Self.workFolderUUID, 0, "Engineering", 1, nil])
        try store.bindInsert(
            insertFolder,
            bindings: [11, Self.smartFolderUUID, 2, "Active Releases", 1, #"{"tag":"launch"}"#]
        )
        try store.bindInsert(insertFolder, bindings: [12, Self.personalFolderUUID, 0, "Journal", 2, nil])

        try seedNotesAndAttachments(in: store, root: root)
        return store
    }

    private func seedNotesAndAttachments(in store: SyntheticNotesSQLiteStore, root: URL) throws {
        let ids = InlineSeedIDs(
            tagLive: "E1000000-0000-4000-8000-000000000001",
            tagOrphan: "E2000000-0000-4000-8000-000000000002",
            linkFound: "E3000000-0000-4000-8000-000000000003",
            linkMissing: "E4000000-0000-4000-8000-000000000004"
        )
        let hashtagUTI = "com.apple.notes.inlinetextattachment.hashtag"
        let linkUTI = "com.apple.notes.inlinetextattachment.link"

        let richZData = try NotesProtobufFixtures.encodeNoteZData([
            SyntheticNoteRun(text: "Launch Checklist <tag>\n", styleType: 0),
            SyntheticNoteRun(text: "Run smoke suite\n", styleType: 103, checked: false),
            SyntheticNoteRun(text: "\u{FFFC} ", attachment: (ids.tagLive, hashtagUTI)),
            SyntheticNoteRun(text: "\u{FFFC} ", attachment: (ids.linkFound, linkUTI)),
            SyntheticNoteRun(text: "\u{FFFC} ", attachment: (ids.linkMissing, linkUTI)),
            SyntheticNoteRun(text: "Spec URL", link: "https://example.test/spec"),
            SyntheticNoteRun(
                text: "\n\u{FFFC}\n\u{FFFC}\n\u{FFFC}\n",
                attachment: (Self.tableAttUUID, "com.apple.notes.table")
            )
        ])
        let simpleZData = try NotesProtobufFixtures.encodeNoteZData([SyntheticNoteRun(text: "Target Note\nBody")])

        let insertData = "INSERT INTO ZICNOTEDATA (Z_PK, Z_ENT, Z_OPT, ZNOTE, ZDATA) VALUES (?, 19, ?, ?, ?);"
        try store.bindInsert(insertData, bindings: [201, 3, 101, richZData])
        try store.bindInsert(insertData, bindings: [202, 1, 102, simpleZData])
        try store.bindInsert(insertData, bindings: [203, 1, 103, Data([0xDE, 0xAD])])
        try store.bindInsert(insertData, bindings: [204, 1, 104, simpleZData])

        let insertNote = """
        INSERT INTO ZICCLOUDSYNCINGOBJECT
        (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT7, ZFOLDER, ZNOTEDATA, ZTITLE1, ZSNIPPET,
         ZCREATIONDATE3, ZMODIFICATIONDATE1, ZISPASSWORDPROTECTED, ZISPINNED)
        VALUES (?, 12, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        try store.bindInsert(insertNote, bindings: [
            101, 5, Self.richNoteUUID, 1, 10, 201, "Launch Checklist", "Run smoke suite",
            780_000_300.0, 780_000_300.0, 0, 1
        ])
        try store.bindInsert(insertNote, bindings: [
            102, 2, Self.targetNoteUUID, 1, 10, 202, "Target Note", "Body",
            780_000_200.0, 780_000_200.0, 0, 0
        ])
        try store.bindInsert(insertNote, bindings: [
            103, 1, Self.lockedNoteUUID, 1, 10, 203, "Vault Secret", "Hidden",
            780_000_100.0, 780_000_100.0, 1, 0
        ])
        try store.bindInsert(insertNote, bindings: [
            104, 1, Self.personalNoteUUID, 2, 12, 204, "Personal Entry", "Private",
            780_000_400.0, 780_000_400.0, 0, 0
        ])

        try seedAttachmentRows(in: store, root: root, inlineIDs: ids)
    }

    private func seedInlineAttachmentRows(in store: SyntheticNotesSQLiteStore, inlineIDs: InlineSeedIDs) throws {
        let insertInline = """
        INSERT INTO ZICCLOUDSYNCINGOBJECT
        (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT4, ZNOTE1, ZTYPEUTI1, ZALTTEXT, ZTOKENCONTENTIDENTIFIER)
        VALUES (?, 9, 1, ?, 1, 101, ?, ?, ?);
        """
        try store.bindInsert(insertInline, bindings: [
            301, inlineIDs.tagLive, "com.apple.notes.inlinetextattachment.hashtag", "#launch", "LAUNCH"
        ])
        try store.bindInsert(insertInline, bindings: [
            302, inlineIDs.tagOrphan, "com.apple.notes.inlinetextattachment.hashtag", "#stale", "STALE"
        ])
        try store.bindInsert(insertInline, bindings: [
            303, inlineIDs.linkFound, "com.apple.notes.inlinetextattachment.link", "Target Note",
            "applenotes://showNote?identifier=\(Self.targetNoteUUID)"
        ])
        try store.bindInsert(insertInline, bindings: [
            304, inlineIDs.linkMissing, "com.apple.notes.inlinetextattachment.link", "Deleted Target",
            "applenotes://showNote?identifier=B9999999-0000-4000-8000-000000000099"
        ])
    }

    private func seedAttachmentRows(
        in store: SyntheticNotesSQLiteStore,
        root: URL,
        inlineIDs: InlineSeedIDs
    ) throws {
        try seedInlineAttachmentRows(in: store, inlineIDs: inlineIDs)

        let mediaPath = "Accounts/\(Self.workAcctUUID)/Media/\(Self.mediaScanUUID)/1_GEN"
        let mediaDir = root.appendingPathComponent(mediaPath, isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        try Data(repeating: 0x89, count: 16).write(to: mediaDir.appendingPathComponent("receipt.png"))

        try store.bindInsert("""
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT6, ZFILENAME, ZGENERATION1)
        VALUES (401, 11, 1, ?, 1, 'receipt.png', '1_GEN');
        """, bindings: [Self.mediaScanUUID])

        let tableData = try NotesProtobufFixtures.encodeTableMergeableData(
            cells: [["Task", "Owner"], ["Reads", "Team"]]
        )
        let audioData = NotesProtobufFixtures.encodeAudioTranscriptMergeableData(words: [
            SyntheticAudioWord(text: "Ship", start: 0.1, duration: 0.2),
            SyntheticAudioWord(text: "<now>", start: 0.4, duration: 0.2),
            SyntheticAudioWord(text: "&", start: 0.7, duration: 0.1),
            SyntheticAudioWord(text: "verify", start: 0.9, duration: 0.3),
            SyntheticAudioWord(text: ".", start: 1.2, duration: 0.05)
        ])
        let insertAtt = """
        INSERT INTO ZICCLOUDSYNCINGOBJECT
        (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT1, ZNOTE, ZMEDIA, ZTYPEUTI, ZTITLE, ZOCRSUMMARY, ZMERGEABLEDATA1)
        VALUES (?, 5, 2, ?, 1, 101, ?, ?, ?, ?, ?);
        """
        try store.bindInsert(insertAtt, bindings: [
            501, Self.tableAttUUID, nil, "com.apple.notes.table", "Plan", nil, tableData
        ])
        try store.bindInsert(insertAtt, bindings: [
            502, Self.audioAttUUID, nil, "com.apple.m4a-audio", "Voice", nil, audioData
        ])
        try store.bindInsert(insertAtt, bindings: [
            503, Self.scanAttUUID, 401, "public.png", "Receipt", "Receipt Total 54.00", nil
        ])
        try store.bindInsert(insertAtt, bindings: [
            504, Self.offloadedAttUUID, nil, "public.png", "CloudScan", nil, nil
        ])
    }
}

struct StubVisionExtractor: DocumentVisionExtractor {
    func extractDocument(from url: URL) async throws -> SmithRecognizedDocument {
        SmithRecognizedDocument(
            text: "Extracted from \(url.lastPathComponent)",
            paragraphs: ["Receipt Total 54.00"],
            tables: [],
            lists: [],
            barcodes: [SmithRecognizedBarcode(symbology: "VNBarcodeSymbologyQR", payload: "QR-42")]
        )
    }

    func extractDocument(from cgImage: CGImage) async throws -> SmithRecognizedDocument {
        SmithRecognizedDocument(text: "CGImage \(cgImage.width)x\(cgImage.height)")
    }
}

extension SyntheticNotesSQLiteStore {
    func seedBulkTags() throws {
        try exec("""
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT8, ZFOLDERTYPE, ZTITLE2, ZPARENT)
        VALUES (710, 15, 1, 'trash-parent', 1, 1, 'Recently Deleted', NULL),
               (711, 15, 1, 'trash-child', 1, 0, 'Child', 710);
        UPDATE ZICCLOUDSYNCINGOBJECT SET ZFOLDER = 711 WHERE Z_PK = 102;
        INSERT INTO ZICCLOUDSYNCINGOBJECT
        (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT7, ZFOLDER, ZTITLE1, ZMARKEDFORDELETION)
        VALUES (712, 12, 1, 'deleted-note', 1, 10, 'Deleted', 1);
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZNOTE1, ZTYPEUTI1, ZALTTEXT, ZMARKEDFORDELETION)
        VALUES (713, 9, 1, 102, 'com.apple.notes.inlinetextattachment.hashtag', '#Hidden', 0),
               (714, 9, 1, 712, 'com.apple.notes.inlinetextattachment.hashtag', '#Gone', 0),
               (715, 9, 1, 101, 'com.apple.notes.inlinetextattachment.hashtag', '#Removed', 1);
        WITH RECURSIVE ids(n) AS (VALUES(1000) UNION ALL SELECT n + 1 FROM ids WHERE n < 1500)
        INSERT INTO ZICCLOUDSYNCINGOBJECT
        (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZACCOUNT7, ZFOLDER, ZTITLE1)
        SELECT n, 12, 1, printf('note-%d', n), 1, 10, 'Bulk' FROM ids;
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZNOTE1, ZTYPEUTI1, ZALTTEXT)
        SELECT Z_PK + 1000, 9, 1, Z_PK, 'com.apple.notes.inlinetextattachment.hashtag', '#Work'
        FROM ZICCLOUDSYNCINGOBJECT WHERE Z_PK BETWEEN 1000 AND 1500;
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZNOTE1, ZTYPEUTI1, ZTOKENCONTENTIDENTIFIER)
        VALUES (3001, 9, 1, 1000, 'com.apple.notes.inlinetextattachment.hashtag', 'work');
        """)
    }

    @discardableResult
    func seedDrawingPreview(
        in root: URL, accountUUID: String, drawingID: String = "C7000000-0000-4000-8000-000000000007"
    ) throws -> String {
        let fallbackDir = root.appendingPathComponent("Accounts/\(accountUUID)/FallbackImages/\(drawingID)")
        try FileManager.default.createDirectory(at: fallbackDir, withIntermediateDirectories: true)
        try Data(repeating: 0x89, count: 16).write(to: fallbackDir.appendingPathComponent("FallbackImage.png"))
        try exec("""
        INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, Z_OPT, ZIDENTIFIER, ZNOTE, ZTYPEUTI)
        VALUES (507, 5, 1, '\(drawingID)', 101, 'com.apple.drawing.2');
        """)
        return drawingID
    }
}

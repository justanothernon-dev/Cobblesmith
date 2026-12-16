import Foundation
import SmithCore
import SmithTestSupport
@testable import CobbleVoiceMemos
@testable import SmithMLContract
import SQLite3
import Testing

@Suite("Voice Memos")
struct VoiceMemosUnitTests {
    @Test(arguments: ["2026-01-23", "2026-01-23T10:15:30Z", "2026-01-23T10:15:30.123+05:30"])
    func acceptsSinceDate(_ date: String) async throws {
        let result = try await runWithoutPermissionHost(["list", "--since", date, "--limit", "1", "--no-direct"])
        #expect(result.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
        #expect(try errorCode(from: result.stdout) == "permission_host_missing")
    }

    @Test(arguments: [
        ["list", "--since", "2026-02-30"],
        ["list", "--since", "2026-01-23T10:15:30Zjunk"],
        ["list", "--since", "2026-01-23T10:15:30"],
        ["list", "--limit", "0"],
        ["list", "--query", "draft", "--limit", "-1"],
        ["list", "--query", "draft", "--limit", "many"]
    ])
    func rejectsInvalidFilters(_ arguments: [String]) async throws {
        let result = try await runWithoutPermissionHost(arguments)
        #expect(result.exitCode == SmithExitCode.usageError.rawValue)
        #expect(try errorCode(from: result.stdout) == "usage_error")
    }

    @Test func looksUpIDsAndSearchesFolders() async throws {
        let fixture = try MemoLibraryFixture()
        let store = LiveTSRPVoiceMemosStore(root: fixture.root)
        let numeric = try await store.recording(matchingID: "42")
        #expect(numeric.id == "42")
        #expect(try await store.recording(matchingID: fixture.activeUUID.lowercased()) == numeric)
        let deleted = try await store.recording(matchingID: fixture.deletedUUID.lowercased())
        #expect(deleted.id == "43")
        #expect(deleted.isDeleted)

        let service = VoiceMemosService(store: store)
        let searched = try await service.list(filter: .init(folder: "idees", query: "cafe"))
        #expect(searched.map(\.id) == ["42"])
        #expect(searched.first?.local == true)
        let byFolderID = try await service.list(filter: .init(folder: "7", limit: 1))
        #expect(byFolderID == searched)
        let recentlyDeleted = try await service.list(filter: .init(includeDeleted: true))
        #expect(recentlyDeleted.map(\.id) == ["43"])
        #expect(recentlyDeleted.first?.local == false)
    }

    @Test func omitsTranscriptForLocalAudioWithoutAtom() async throws {
        let fixture = try MemoLibraryFixture()
        let service = VoiceMemosService(store: LiveTSRPVoiceMemosStore(root: fixture.root))
        let detail = try await service.get(id: fixture.activeUUID)
        #expect(detail.id == "42")
        #expect(detail.title == "Café Notes")
        #expect(detail.local == true)
        #expect(detail.transcript == nil)
    }

    @Test func readsAppleEmbeddedTranscriptOnGet() async throws {
        let fixture = try MemoLibraryFixture()
        let transcript = """
        {"attributedString":["Field notes",{"timeRange":[0.25,1.5]}],"locale":{"identifier":"en_US","current":0}}
        """
        let userData = atom("udta", payload: atom("tsrp", payload: Data(transcript.utf8)))
        try atom("moov", payload: atom("trak", payload: userData)).write(to: fixture.audio)

        let service = VoiceMemosService(store: LiveTSRPVoiceMemosStore(root: fixture.root))
        let summary = try #require(try await service.list().first)
        #expect(summary.hasTranscript == true)
        let result = try await service.get(id: fixture.activeUUID)
        #expect(result.id == "42")
        #expect(result.title == "Café Notes")
        #expect(result.local == true)
        #expect(result.hasTranscript == true)
        #expect(result.transcript == "Field notes")
        #expect(result.segments == nil)

        let withSegments = try await service.get(id: fixture.activeUUID, includeSegments: true)
        #expect(withSegments.segments == [TranscriptSegment(start: 0.25, end: 1.5, text: "Field notes")])
    }

    @Test func defaultExportValidatesBeforeCreatingDirAndNeverDeletesExistingDirectory() async throws {
        let fixture = try MemoLibraryFixture()
        let service = VoiceMemosService(store: LiveTSRPVoiceMemosStore(root: fixture.root))

        // Protected temporaryRoot must fail before creating cobble-memos/.
        let protectedRoot = fixture.root.appendingPathComponent("protected-tmp", isDirectory: true)
        let protectedError = await #expect(throws: SmithError.self) {
            try await service.exportAudio(for: "42", to: nil, temporaryRoot: protectedRoot)
        }
        #expect(protectedError?.code == "overwrite_refused")
        #expect(!FileManager.default.fileExists(atPath: protectedRoot.path))

        // Pre-existing directory at default export path must never be removed.
        let tempRoot = fixture.output.appendingPathComponent("default-tmp", isDirectory: true)
        let memosDir = tempRoot.appendingPathComponent("cobble-memos", isDirectory: true)
        let collisionDir = memosDir.appendingPathComponent("42-Café-Notes.qta", isDirectory: true)
        let sentinel = collisionDir.appendingPathComponent("keep.txt")
        try FileManager.default.createDirectory(at: collisionDir, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: sentinel)

        let receipt = try await service.exportAudio(for: "42", to: nil, temporaryRoot: tempRoot)
        #expect(FileManager.default.fileExists(atPath: sentinel.path))
        #expect(receipt.path != collisionDir.path)
        #expect(receipt.path.hasPrefix(memosDir.appendingPathComponent("42-Café-Notes-").path))
        #expect(FileManager.default.fileExists(atPath: receipt.path))
    }

    @Test func exportsIntoDirectoryAndProtectsLibrary() async throws {
        let fixture = try MemoLibraryFixture()
        let service = VoiceMemosService(store: LiveTSRPVoiceMemosStore(root: fixture.root))
        let database = try Data(contentsOf: fixture.database)
        let original = try Data(contentsOf: fixture.audio)
        let receipt = try await service.exportAudio(for: fixture.activeUUID, to: fixture.output)
        let saved = fixture.output.appendingPathComponent(fixture.audio.lastPathComponent)
        #expect(receipt.path == saved.path)
        #expect(receipt.bytes == original.count)
        #expect(receipt.mimeType == "audio/x-quicktime")
        #expect(try Data(contentsOf: saved) == original)

        let link = fixture.output.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: fixture.root)
        let newFileInLibrary = link.appendingPathComponent("missing/export.qta")
        for destination in [fixture.audio, fixture.database, fixture.root, newFileInLibrary, saved] {
            let error = await #expect(throws: SmithError.self) {
                try await service.exportAudio(for: "42", to: destination)
            }
            #expect(error?.code == "overwrite_refused")
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("missing").path))
        #expect(try Data(contentsOf: fixture.audio) == original)
        #expect(try Data(contentsOf: fixture.database) == database)

        let nested = fixture.output.appendingPathComponent("new/folder/export.qta")
        _ = try await service.exportAudio(for: "42", to: nested)
        #expect(try Data(contentsOf: nested) == original)
    }

    @Test func mapsTSRPErrors() async throws {
        let fixture = try MemoLibraryFixture()
        let missingRoot = LiveTSRPVoiceMemosStore(root: fixture.output)
        let missingStore = await #expect(throws: SmithError.self) {
            try await missingRoot.listRecordings(filter: .init())
        }
        #expect(missingStore?.code == "voice_memos_not_found")
        #expect(missingStore?.exitCode == .notFound)

        let store = LiveTSRPVoiceMemosStore(root: fixture.root)
        let missingRecording = await #expect(throws: SmithError.self) {
            try await store.recording(matchingID: "404")
        }
        #expect(missingRecording?.code == "not_found")
        #expect(missingRecording?.exitCode == .notFound)
        let cloudOnly = await #expect(throws: SmithError.self) {
            try await store.embeddedTranscript(for: "43")
        }
        #expect(cloudOnly?.code == "icloud_only")
        #expect(cloudOnly?.remediation == "Open Voice Memos, download the recording to this Mac, and retry.")

        let permission = LiveTSRPVoiceMemosStore.mapError(.storeNotReadable)
        #expect(permission.code == "permission_denied")
        #expect(permission.exitCode == .permissionOrGuardBlocked)
        #expect(permission.missingPermission == "full_disk_access")
        #expect(permission.remediation?.contains("Cobblesmith.app") == true)
        #expect(permission.remediation?.contains("--direct") == true)
        #expect(LiveTSRPVoiceMemosStore.mapError(.invalidLimit(0)).exitCode == .usageError)

        let runtimeErrors = [
            (LiveTSRPVoiceMemosStore.mapError(.databaseBusy), "database_busy"),
            (LiveTSRPVoiceMemosStore.mapError(.timedOut), "timed_out"),
            (LiveTSRPVoiceMemosStore.mapError(.unsupportedSchema), "unsupported_schema"),
            (LiveTSRPVoiceMemosStore.mapError(.queryFailed("Fixture failure")), "query_failed"),
            (LiveTSRPVoiceMemosStore.mapError(.malformedAudioFile), "malformed_audio_file"),
            (LiveTSRPVoiceMemosStore.mapError(.malformedTranscript), "malformed_transcript")
        ]
        for (error, code) in runtimeErrors {
            #expect(error.code == code)
            #expect(error.exitCode == .runtimeOrUncertainFailure)
            #expect(error.remediation?.isEmpty == false)
        }
    }

    private func runWithoutPermissionHost(_ arguments: [String]) async throws -> TestProcessOutput {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memos-filters")
        defer { try? FileManager.default.removeItem(at: dir) }
        let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let executable = try await AudioFixtureBuilder.locateCobbleExecutable(repoRoot: repoRoot)
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = dir.path
        environment["COBBLE_APP_BUNDLE"] = dir.appendingPathComponent("MissingCobblesmith.app").path
        environment.removeValue(forKey: "COBBLE_IN_PERMISSION_HOST")
        return try await AudioFixtureBuilder.runProcess(
            executable: executable, arguments: ["memos"] + arguments, environment: environment
        )
    }

    private func errorCode(from json: String) throws -> String? {
        let payload = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        return (payload?["error"] as? [String: Any])?["code"] as? String
    }
}

private func atom(_ type: String, payload: Data = Data()) -> Data {
    var size = UInt32(payload.count + 8).bigEndian
    return withUnsafeBytes(of: &size) { Data($0) } + Data(type.utf8) + payload
}

private final class MemoLibraryFixture {
    let directory: URL
    let activeUUID = "134C74DF-15E6-4924-80DD-2C32FEDEF2AB"
    let deletedUUID = "7D53452B-EDC7-4E15-A8BB-C758B6E0A5A6"

    var root: URL { directory.appendingPathComponent("Recordings") }
    var output: URL { directory.appendingPathComponent("Exports") }
    var database: URL { root.appendingPathComponent("CloudRecordings.db") }
    var audio: URL { root.appendingPathComponent("notes.qta") }

    init() throws {
        directory = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-tsrp-fixture")
        do {
            for folder in [root, output] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try writeDatabase()
            try atom("moov", payload: atom("trak")).write(to: audio)
            try Data().write(to: root.appendingPathComponent("evicted.m4a"))
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func writeDatabase() throws {
        var connection: OpaquePointer?
        let opened = sqlite3_open(database.path, &connection)
        defer { sqlite3_close(connection) }
        try #require(opened == SQLITE_OK)
        let schema = """
            CREATE TABLE ZFOLDER (Z_PK INTEGER PRIMARY KEY, ZENCRYPTEDNAME TEXT, ZRANK INTEGER);
            INSERT INTO ZFOLDER VALUES (7, 'Idées', 0);
            CREATE TABLE ZCLOUDRECORDING (
                Z_PK INTEGER PRIMARY KEY, ZDATE REAL, ZPATH TEXT, ZEVICTIONDATE REAL,
                ZFOLDER INTEGER, ZENCRYPTEDTITLE TEXT, ZUNIQUEID TEXT
            );
            INSERT INTO ZCLOUDRECORDING VALUES
                (42, 790000000, 'notes.qta', NULL, 7, 'Café Notes', '\(activeUUID)'),
                (43, 780000000, 'evicted.m4a', 790000000, NULL, 'Deleted Draft', '\(deletedUUID)');
            """
        let inserted = sqlite3_exec(connection, schema, nil, nil, nil)
        try #require(inserted == SQLITE_OK)
    }
}

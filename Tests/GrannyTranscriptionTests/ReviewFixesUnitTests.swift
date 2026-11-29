import Foundation
import GrannyCore
@testable import GrannyTranscription
import SQLite3
import Testing

@Suite("Transcription Review Fixes")
struct ReviewFixesUnitTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Silent transcript preserves empty text, segments, and optional words keys in JSON")
    func silentTranscriptPreservesRequiredJSONFields() throws {
        let silent = TranscriptionResultItem(
            file: "/tmp/silent.wav",
            text: "",
            duration: 1.0,
            characters: 0,
            segments: [],
            words: []
        )
        let data = try GrannyJSON.encode(
            GrannyResponseEnvelope(meta: GrannyMeta(command: "transcribe"), results: [silent]),
            preservingEmptyFor: ["text", "segments", "words"]
        )
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let first = try #require((raw?["results"] as? [[String: Any]])?.first)
        #expect(first["text"] as? String == "")
        #expect((first["segments"] as? [Any])?.isEmpty == true)
        #expect((first["words"] as? [Any])?.isEmpty == true)
    }

    @Test("Export and spill refuse destinations inside Apple Group Containers")
    func exportAndSpillRefuseAppleGroupContainers() throws {
        let tempHome = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-group-guard")
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let groupContainer = tempHome.appendingPathComponent(
            "Library/Group Containers/group.com.apple.VoiceMemos.shared", isDirectory: true
        )
        try FileManager.default.createDirectory(at: groupContainer, withIntermediateDirectories: true)

        let targetInContainer = groupContainer.appendingPathComponent("leaked.json")
        #expect(throws: GrannyError.self) {
            try TranscriptExporter.ensureSafeWriteDestination(
                targetInContainer,
                environment: ["HOME": tempHome.path]
            )
        }
        #expect(!FileManager.default.fileExists(atPath: targetInContainer.path))
    }

    @Test("Partial export failure cleans up previously staged files and leaves no half-written outputs")
    func partialExportFailureLeavesNoPartialFiles() throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-atomic-export")
        defer { try? FileManager.default.removeItem(at: dir) }

        let blockingDir = dir.appendingPathComponent("blocked.srt", isDirectory: true)
        try FileManager.default.createDirectory(at: blockingDir, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: blockingDir.appendingPathComponent("child.txt"))

        let jsonTarget = dir.appendingPathComponent("output.json")
        let item = TranscriptionResultItem(
            file: "/tmp/demo.wav", text: "Hello.", duration: 1.0, characters: 6,
            segments: [TranscriptSegment(start: 0, end: 1, text: "Hello.")]
        )
        let targets = [
            ExportTarget(format: .json, url: jsonTarget),
            ExportTarget(format: .srt, url: blockingDir)
        ]

        #expect(throws: GrannyError.self) {
            _ = try TranscriptExporter.write(item, to: targets)
        }
        #expect(!FileManager.default.fileExists(atPath: jsonTarget.path))
    }

    @Test("WebVTT escapes cue markup characters and long spill stems clamp safely")
    func webVTTEscapesAndSpillClampsLongStems() throws {
        let vtt = TranscriptExporter.renderVTT(segments: [
            TranscriptSegment(start: 0, end: 1.2, text: "Compare A < B & C > D")
        ])
        #expect(vtt.contains("Compare A &lt; B &amp; C &gt; D"))

        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-long-spill")
        defer { try? FileManager.default.removeItem(at: dir) }
        let longName = String(repeating: "segment-", count: 30) + ".wav"
        let fakeSource = dir.appendingPathComponent(longName)
        let item = TranscriptionResultItem(file: fakeSource.path, text: "Long", duration: 1, characters: 4)
        let spilled = try TranscriptExporter.spill(item, source: fakeSource, directory: dir)
        #expect(spilled.lastPathComponent.count <= 110)
        #expect(FileManager.default.fileExists(atPath: spilled.path))
    }

    @Test("transcribeFile delegates to batch pipeline and honors export options and startOffset")
    func transcribeFileHonorsExportAndStartOffset() async throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-single-delegate")
        let staging = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-single-stage")
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: staging)
        }

        let wav = dir.appendingPathComponent("clip.wav")
        try AudioFixtureBuilder.writeSineWAV(to: wav, durationSeconds: 0.5)
        let outTxt = dir.appendingPathComponent("out.txt").path

        let engine = RecordingFixtureEngine(
            output: RawTranscriptionOutput(
                text: "Delegated single file.",
                duration: 0.5,
                segments: [TranscriptSegment(start: 0, end: 0.5, text: "Delegated single file.")]
            )
        )
        let service = TranscriptionService(engine: engine, temporaryRoot: staging)
        let item = try await service.transcribeFile(
            at: wav, options: TranscriptionOptions(format: .txt, outPath: outTxt)
        )
        #expect(item.saved == [outTxt])
        #expect(item.text == nil)

        let shifted = TranscriptionService.applyingStartOffset(
            2.5,
            to: RawTranscriptionOutput(
                text: "Delayed",
                duration: 1.0,
                words: [TranscriptWord(word: "Delayed", start: 0.1, end: 0.5)],
                segments: [TranscriptSegment(start: 0.1, end: 0.5, text: "Delayed")]
            )
        )
        #expect(shifted.words.first?.start == 2.6)
        #expect(shifted.segments.first?.end == 3.0)
    }

    @Test("Built granny binary links zero NemoTextProcessing or Rust runtime symbols and installer ships notices")
    func binaryHasZeroRustSymbolsAndInstallerBundlesNotices() throws {
        let binaryURL = try AudioFixtureBuilder.locateGrannyExecutable(repoRoot: repoRoot)
        let nmRun = try AudioFixtureBuilder.runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/nm"),
            arguments: ["-gU", binaryURL.path]
        )
        #expect(nmRun.exitCode == 0)
        #expect(!nmRun.stdout.contains("nemo_normalize"))
        #expect(!nmRun.stdout.contains("rust_eh_personality"))
        #expect(!nmRun.stdout.contains("NemoTextProcessing"))

        let tempHome = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-notices-install")
        defer { try? FileManager.default.removeItem(at: tempHome) }
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = tempHome.path
        env["GRANNY_PREBUILT_BIN_DIR"] = binaryURL.deletingLastPathComponent().path
        env["GRANNY_SKIP_LAUNCHSERVICES_SMOKE"] = "1"
        env["PATH"] = "\(tempHome.appendingPathComponent(".local/bin").path):/opt/homebrew/bin:/usr/bin:/bin"

        let install = try AudioFixtureBuilder.runProcess(
            executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [repoRoot.appendingPathComponent("scripts/install-macos.sh").path, "--sign-identity", "-"],
            environment: env
        )
        #expect(install.exitCode == 0, "Installer failed: \(install.stderr)")
        let appNotices = tempHome.appendingPathComponent(
            "Applications/Granny.app/Contents/Resources/THIRD_PARTY_NOTICES.md"
        )
        let cliNotices = tempHome.appendingPathComponent(".local/opt/granny/current/THIRD_PARTY_NOTICES.md")
        #expect(FileManager.default.fileExists(atPath: appNotices.path))
        #expect(FileManager.default.fileExists(atPath: cliNotices.path))
    }

    @Test("Untitled Voice Memos are discoverable by searching Untitled Recording")
    func untitledMemoIsSearchableByDisplayedTitle() async throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-untitled-memo")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("CloudRecordings.db")
        var conn: OpaquePointer?
        try #require(sqlite3_open(dbURL.path, &conn) == SQLITE_OK)
        defer { sqlite3_close(conn) }
        let sql = """
            CREATE TABLE ZFOLDER (Z_PK INTEGER PRIMARY KEY, ZENCRYPTEDNAME TEXT, ZRANK INTEGER);
            CREATE TABLE ZCLOUDRECORDING (
                Z_PK INTEGER PRIMARY KEY, ZDATE REAL, ZPATH TEXT, ZEVICTIONDATE REAL,
                ZFOLDER INTEGER, ZENCRYPTEDTITLE TEXT, ZUNIQUEID TEXT
            );
            INSERT INTO ZCLOUDRECORDING VALUES (9, 790000000, 'raw.m4a', NULL, NULL, NULL, NULL);
            """
        try #require(sqlite3_exec(conn, sql, nil, nil, nil) == SQLITE_OK)

        let service = VoiceMemosService(store: LiveTSRPVoiceMemosStore(root: dir))
        let found = try await service.search(query: "untitled recording")
        #expect(found.map(\.id) == ["9"])
    }
}

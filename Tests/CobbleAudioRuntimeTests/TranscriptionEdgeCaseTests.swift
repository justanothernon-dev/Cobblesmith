import Darwin
import Foundation
@testable import SmithCore
@testable import CobbleMLRuntime
import CobbleVoiceMemos
@testable import SmithMLContract
import SQLite3
import SmithTestSupport
import Testing

@Suite("Transcription edge cases")
struct TranscriptionEdgeCaseTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("Silent transcript preserves empty text, segments, and optional words keys in JSON")
    func silentTranscriptPreservesRequiredJSONFields() throws {
        let output = FluidAudioTranscriptionEngine.diarizedOutput(
            text: "", duration: 1, words: [], diarization: .init(probabilities: [], frameCount: 0, numSpeakers: 8)
        )
        let silent = TranscriptionResultItem(
            file: "/tmp/silent.wav", text: output.text, duration: output.duration, characters: 0,
            segments: output.segments,
            words: output.words
        )
        let data = try SmithRenderer.renderList(SmithPage(results: [silent])).stdout
        let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let first = try #require((raw?["results"] as? [[String: Any]])?.first)
        #expect(first["text"] as? String == "")
        #expect((first["segments"] as? [Any])?.isEmpty == true)
        #expect((first["words"] as? [Any])?.isEmpty == true)
    }

    @Test("Export and spill refuse Apple Group Containers including symlinks across boundaries")
    func exportAndSpillRefuseAppleGroupContainers() throws {
        let tempHome = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-group-guard")
        let safeDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-safe-out")
        defer {
            try? FileManager.default.removeItem(at: tempHome)
            try? FileManager.default.removeItem(at: safeDir)
        }
        let groupContainer = tempHome.appendingPathComponent(
            "Library/Group Containers/group.com.apple.VoiceMemos.shared", isDirectory: true
        )
        try FileManager.default.createDirectory(at: groupContainer, withIntermediateDirectories: true)
        let env = ["HOME": tempHome.path]
        let item = TranscriptionResultItem(
            file: "/tmp/demo.wav", text: "Hello.", duration: 1.0, characters: 6,
            segments: [TranscriptSegment(start: 0, end: 1, text: "Hello.")]
        )

        let directTarget = groupContainer.appendingPathComponent("leaked.json")
        let linkInsideProtected = groupContainer.appendingPathComponent("escape.json")
        try FileManager.default.createSymbolicLink(
            at: linkInsideProtected, withDestinationURL: safeDir.appendingPathComponent("real.json")
        )
        let danglingIntoProtected = safeDir.appendingPathComponent("dangling.json")
        try FileManager.default.createSymbolicLink(
            at: danglingIntoProtected, withDestinationURL: groupContainer.appendingPathComponent("future.json")
        )

        for candidate in [directTarget, linkInsideProtected, danglingIntoProtected] {
            #expect(throws: SmithError.self) {
                _ = try TranscriptExporter.write(
                    item, to: [ExportTarget(format: .json, url: candidate)], environment: env
                )
            }
        }
        #expect(!FileManager.default.fileExists(atPath: directTarget.path))
        #expect(!FileManager.default.fileExists(atPath: safeDir.appendingPathComponent("real.json").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: groupContainer.path) == ["escape.json"])
    }

    @Test("Partial export failure restores pre-existing outputs intact and leaves no temp or backup files")
    func partialExportFailureLeavesNoPartialFiles() throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-atomic-export")
        defer { try? FileManager.default.removeItem(at: dir) }

        let blockingDir = dir.appendingPathComponent("blocked.srt", isDirectory: true)
        try FileManager.default.createDirectory(at: blockingDir, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: blockingDir.appendingPathComponent("child.txt"))

        let jsonTarget = dir.appendingPathComponent("output.json")
        try Data("ORIGINAL-JSON".utf8).write(to: jsonTarget)
        let item = TranscriptionResultItem(
            file: "/tmp/demo.wav", text: "Hello.", duration: 1.0, characters: 6,
            segments: [TranscriptSegment(start: 0, end: 1, text: "Hello.")]
        )
        #expect(throws: SmithError.self) {
            _ = try TranscriptExporter.write(item, to: [
                ExportTarget(format: .json, url: jsonTarget),
                ExportTarget(format: .srt, url: blockingDir)
            ])
        }
        #expect(try String(contentsOf: jsonTarget, encoding: .utf8) == "ORIGINAL-JSON")

        let srtTarget = dir.appendingPathComponent("output.srt")
        try Data("ORIGINAL-SRT".utf8).write(to: srtTarget)
        let stagedFirst = dir.appendingPathComponent(".cobble-export-first.tmp")
        try Data("NEW-JSON".utf8).write(to: stagedFirst)
        let missingSecond = dir.appendingPathComponent(".cobble-export-missing.tmp")
        #expect(throws: (any Error).self) {
            try SmithPublishedFile.commit([
                .init(temp: stagedFirst, destination: jsonTarget),
                .init(temp: missingSecond, destination: srtTarget)
            ], overwrite: true, policy: TranscriptExporter.publication)
        }
        #expect(try String(contentsOf: jsonTarget, encoding: .utf8) == "ORIGINAL-JSON")
        #expect(try String(contentsOf: srtTarget, encoding: .utf8) == "ORIGINAL-SRT")

        // Verify rollback never deletes a destination already replaced by a concurrent writer.
        let concurrentBackup = dir.appendingPathComponent(".cobble-backup-race.tmp")
        try Data("OLD-BACKUP".utf8).write(to: concurrentBackup)
        let foreignTemp = dir.appendingPathComponent(".foreign.tmp")
        try Data("CONCURRENT-WRITER".utf8).write(to: foreignTemp)
        let descriptor = try SmithPathSafety.openOutputDirectory(dir)
        defer { close(descriptor) }
        let target = SmithPublishedFile.Entry(url: jsonTarget, directory: descriptor)
        let staleIdentity = try #require(target.info())
        _ = Darwin.rename(foreignTemp.path, jsonTarget.path)
        try SmithPublishedFile.rollback([
            .init(destination: target, backup: .init(url: concurrentBackup, directory: descriptor),
                  identity: staleIdentity)
        ], policy: TranscriptExporter.publication)
        #expect(try String(contentsOf: jsonTarget, encoding: .utf8) == "CONCURRENT-WRITER")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix(".cobble-") }
        #expect(leftovers.isEmpty)
    }

    @Test("Duplicate symlinked targets and symlink loops fail closed before writing")
    func duplicateSymlinkTargetsAndSymlinkLoopsFailClosed() throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-symlink-edges")
        defer { try? FileManager.default.removeItem(at: dir) }

        let sharedFile = dir.appendingPathComponent("shared.out")
        try Data("KEEP".utf8).write(to: sharedFile)
        let aliasA = dir.appendingPathComponent("a.json")
        let aliasB = dir.appendingPathComponent("b.txt")
        try FileManager.default.createSymbolicLink(at: aliasA, withDestinationURL: sharedFile)
        try FileManager.default.createSymbolicLink(at: aliasB, withDestinationURL: sharedFile)

        let item = TranscriptionResultItem(
            file: "/tmp/demo.wav", text: "Hello.", duration: 1.0, characters: 6,
            segments: [TranscriptSegment(start: 0, end: 1, text: "Hello.")]
        )
        #expect(throws: SmithError.self) {
            _ = try TranscriptExporter.write(item, to: [
                ExportTarget(format: .json, url: aliasA),
                ExportTarget(format: .txt, url: aliasB)
            ])
        }
        #expect(try String(contentsOf: sharedFile, encoding: .utf8) == "KEEP")
        let leakedTemps = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasPrefix(".cobble-") }
        #expect(leakedTemps.isEmpty)

        let loopA = dir.appendingPathComponent("loop-a")
        let loopB = dir.appendingPathComponent("loop-b")
        try FileManager.default.createSymbolicLink(atPath: loopA.path, withDestinationPath: loopB.path)
        try FileManager.default.createSymbolicLink(atPath: loopB.path, withDestinationPath: loopA.path)
        #expect(throws: SmithError.self) {
            try TranscriptExporter.ensureSafeWriteDestination(loopA.appendingPathComponent("out.json"))
        }
    }

    @Test("WebVTT escapes cue markup, --out-dir keeps Unicode stems, and spill clamps UTF-8 bytes")
    func webVTTEscapesAndSpillClampsLongStems() throws {
        let vtt = TranscriptExporter.renderVTT(segments: [
            TranscriptSegment(start: 0, end: 1.2, text: "Compare A < B & C > D")
        ])
        #expect(vtt.contains("Compare A &lt; B &amp; C &gt; D"))

        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-long-spill")
        defer { try? FileManager.default.removeItem(at: dir) }
        let japaneseA = dir.appendingPathComponent("会議メモ壱.wav")
        let japaneseB = dir.appendingPathComponent("会議メモ弐.wav")
        let planned = try #require(try TranscriptExporter.plan(
            inputs: [japaneseA, japaneseB],
            options: TranscriptionOptions(format: .json, outDir: dir.path)
        ))
        #expect(planned[0][0].url.lastPathComponent == "会議メモ壱.json")
        #expect(planned[1][0].url.lastPathComponent == "会議メモ弐.json")

        let longName = String(repeating: "café-日本語-", count: 25) + ".wav"
        let fakeSource = dir.appendingPathComponent(longName)
        let item = TranscriptionResultItem(file: fakeSource.path, text: "Long", duration: 1, characters: 4)
        let spilled = try TranscriptExporter.spill(item, source: fakeSource, directory: dir)
        #expect(spilled.lastPathComponent.utf8.count <= 110)
        #expect(FileManager.default.fileExists(atPath: spilled.path))
    }
}

extension TranscriptionEdgeCaseTests {
    @Test("transcribeFile delegates to batch pipeline and honors export options and startOffset")
    func transcribeFileHonorsExportAndStartOffset() async throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-single-delegate")
        let staging = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-single-stage")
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
            0.02,
            to: RawTranscriptionOutput(
                text: "Delayed",
                duration: 1.0,
                words: [TranscriptWord(word: "Delayed", start: 0.1, end: 0.5)],
                segments: [TranscriptSegment(start: 0.1, end: 0.5, text: "Delayed")]
            )
        )
        #expect(abs((shifted.words.first?.start ?? 0) - 0.12) < 0.0001)
        #expect(abs((shifted.segments.first?.end ?? 0) - 0.52) < 0.0001)
    }

    @Test("Built cobble binary links zero NemoTextProcessing or Rust runtime symbols and installer ships notices")
    func binaryHasZeroRustSymbolsAndInstallerBundlesNotices() async throws {
        let binaryURL = try await AudioFixtureBuilder.locateCobbleExecutable(repoRoot: repoRoot)
        let nmRun = try await AudioFixtureBuilder.runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/nm"),
            arguments: ["-a", binaryURL.path]
        )
        #expect(nmRun.exitCode == 0)
        #expect(!nmRun.stdout.contains("nemo_normalize"))
        #expect(!nmRun.stdout.contains("rust_eh_personality"))
        #expect(!nmRun.stdout.contains("NemoTextProcessing"))

        let tempHome = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-notices-install")
        defer { try? FileManager.default.removeItem(at: tempHome) }
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = tempHome.path
        env["COBBLE_PREBUILT_BIN_DIR"] = binaryURL.deletingLastPathComponent().path
        env["COBBLE_SKIP_LAUNCHSERVICES_SMOKE"] = "1"
        env["PATH"] = "\(tempHome.appendingPathComponent(".local/bin").path):/opt/homebrew/bin:/usr/bin:/bin"

        let install = try await AudioFixtureBuilder.runProcess(
            executable: URL(fileURLWithPath: "/bin/bash"),
            arguments: [repoRoot.appendingPathComponent("scripts/install-macos.sh").path, "--sign-identity", "-"],
            environment: env
        )
        #expect(install.exitCode == 0, "Installer failed: \(install.stderr)")
        let appNotices = tempHome.appendingPathComponent(
            "Applications/Cobblesmith.app/Contents/Resources/THIRD_PARTY_NOTICES.md"
        )
        let cliNotices = tempHome.appendingPathComponent(".local/opt/cobble/current/THIRD_PARTY_NOTICES.md")
        #expect(FileManager.default.fileExists(atPath: appNotices.path))
        #expect(FileManager.default.fileExists(atPath: cliNotices.path))
    }

    @Test("Untitled Voice Memos are discoverable by searching Untitled Recording")
    func untitledMemoIsSearchableByDisplayedTitle() async throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-untitled-memo")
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

    @Test("CoalescedLoad isolates single-waiter cancellation and SmithSignalCleanup registers cleanly")
    func coalescedLoadAndSignalCleanup() async throws {
        let token = SmithSignalCleanup.register {}
        SmithSignalCleanup.unregister(token)

        let (release, releaseLoad) = AsyncStream<Void>.makeStream()
        let load = CoalescedLoad<String> {
            for await _ in release { break }
            return "loaded"
        }
        let first = Task { try await load.value() }
        let second = Task { try await load.value() }
        while await load.waiterCount < 2 { await Task.yield() }
        first.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await first.value
        }
        #expect(await load.waiterCount == 1)
        #expect(await !load.isFinished)
        releaseLoad.yield()
        #expect(try await second.value == "loaded")
    }

    @Test("MediaAudioDecoder decodes CoreAudio formats beyond the original 6 extensions (FLAC and AIFF)")
    func decoderAcceptsFLACAndAIFFWithoutExtensionGate() async throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-extra-formats")
        let staging = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-extra-stage")
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: staging)
        }

        let wav = dir.appendingPathComponent("source.wav")
        try AudioFixtureBuilder.writeSineWAV(to: wav, durationSeconds: 0.5)
        let flac = dir.appendingPathComponent("source.flac")
        let aiff = dir.appendingPathComponent("source.aiff")
        let afconvert = URL(fileURLWithPath: "/usr/bin/afconvert")
        let flacRun = try await AudioFixtureBuilder.runProcess(
            executable: afconvert, arguments: ["-f", "flac", "-d", "flac", wav.path, flac.path]
        )
        let aiffRun = try await AudioFixtureBuilder.runProcess(
            executable: afconvert, arguments: ["-f", "AIFF", "-d", "BEI16", wav.path, aiff.path]
        )
        #expect(flacRun.exitCode == 0)
        #expect(aiffRun.exitCode == 0)

        for input in [flac, aiff] {
            let decoded = try await MediaAudioDecoder.withStagedPCM(from: input, temporaryRoot: staging) { staged in
                (staged.sampleRate, staged.channels, staged.duration)
            }
            #expect(decoded.0 == 16_000)
            #expect(decoded.1 == 1)
            #expect(decoded.2 > 0.3)
            #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
        }
    }

    @Test("SpeakerAligner smooths 1-word mid-sentence and punctuation jitter while preserving paused backchannels")
    func speakerAlignerSmoothsMidSentenceJitterAndPreservesBackchannels() {
        // 8 seconds (800 x 10 ms frames), 2 speakers with >= 2.0 s speech each so smoothing activates.
        let frameCount = 800
        let numSpeakers = 2
        var probs = [Float](repeating: 0, count: frameCount * numSpeakers)
        func setSpeaker(_ slot: Int, from startFrame: Int, to endFrame: Int) {
            for frame in startFrame..<endFrame {
                probs[frame * numSpeakers] = slot == 0 ? 0.9 : 0
                probs[frame * numSpeakers + 1] = slot == 1 ? 0.9 : 0
            }
        }
        setSpeaker(0, from: 0, to: 400)
        setSpeaker(1, from: 400, to: 800)
        // 1-word mid-sentence blip of speaker 1 at 0.8s-1.0s
        setSpeaker(1, from: 80, to: 105)
        // 1-word early boundary at 3.7s-4.0s right before period at 3.9s
        setSpeaker(1, from: 365, to: 400)
        // Paused backchannel of speaker 0 at 6.0s-6.3s (> 0.35s gap before and after)
        setSpeaker(0, from: 595, to: 635)

        let words = [
            TranscriptWord(word: "We", start: 0.2, end: 0.4),
            TranscriptWord(word: "were", start: 0.5, end: 0.7),
            TranscriptWord(word: "talking", start: 0.85, end: 1.05),
            TranscriptWord(word: "about", start: 1.15, end: 1.4),
            TranscriptWord(word: "shipping", start: 3.3, end: 3.6),
            TranscriptWord(word: "Friday.", start: 3.7, end: 3.95),
            TranscriptWord(word: "Sounds", start: 4.1, end: 4.4),
            TranscriptWord(word: "good", start: 4.5, end: 4.8),
            TranscriptWord(word: "Yeah", start: 6.0, end: 6.2),
            TranscriptWord(word: "agreed.", start: 6.9, end: 7.3)
        ]

        let aligned = SpeakerAligner.align(
            words: words, probabilities10ms: probs, frameCount: frameCount, numSpeakers: numSpeakers, duration: 8.0
        )
        #expect(aligned.words.map(\.speaker) == [
            "SPEAKER_00", "SPEAKER_00", "SPEAKER_00", "SPEAKER_00",
            "SPEAKER_00", "SPEAKER_00",
            "SPEAKER_01", "SPEAKER_01",
            "SPEAKER_00",
            "SPEAKER_01"
        ])
    }
}

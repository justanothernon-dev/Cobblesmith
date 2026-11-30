import Foundation
import GrannyCore
import GrannyTranscription
import Testing

@Suite("Memo Transcription Acceptance")
struct MemoTranscriptionAcceptanceTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test("transcribeMemo resolves exact ID and unique title, composes with flags, and cleans staging")
    func transcribeMemoResolvesIDAndTitleAndComposesWithFlags() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-memo-tx-fixtures")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-memo-tx-staging")
        let outDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-memo-tx-out")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
            try? FileManager.default.removeItem(at: outDir)
        }

        let m4aURL = fixturesDir.appendingPathComponent("design-sync.m4a")
        try await AudioFixtureBuilder.writeSyntheticM4A(to: m4aURL, durationSeconds: 0.6)
        let originalBytes = try Data(contentsOf: m4aURL)
        let store = FixtureVoiceMemosStore(records: [
            VoiceMemoRecord(
                id: "42", uniqueId: "UUID-DESIGN-SYNC-42", title: "Design Sync",
                date: Date(timeIntervalSince1970: 1_750_000_000), duration: 0.6,
                localAudioURL: m4aURL, localAudioSize: originalBytes.count
            )
        ])
        let engine = RecordingFixtureEngine(
            output: RawTranscriptionOutput(
                text: "Ship the memo command.",
                duration: 0.6,
                words: [
                    TranscriptWord(word: "Ship", start: 0.0, end: 0.2, speaker: "SPEAKER_00"),
                    TranscriptWord(word: "memo.", start: 0.2, end: 0.6, speaker: "SPEAKER_00")
                ],
                segments: [
                    TranscriptSegment(start: 0.0, end: 0.6, text: "Ship the memo command.", speaker: "SPEAKER_00")
                ]
            )
        )
        let service = TranscriptionService(engine: engine, temporaryRoot: stagingRoot)

        let byID = try await service.transcribeMemo(
            matching: "42", store: store, options: TranscriptionOptions(includeWords: true, diarize: true)
        )
        #expect(byID.memoId == "42")
        #expect(byID.title == "Design Sync")
        #expect(byID.text == "Ship the memo command.")
        #expect(byID.words?.count == 2)
        #expect(engine.recordedConfigurations.contains(where: { $0.diarize == true }))
        #expect(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path).isEmpty)

        let outPath = outDir.appendingPathComponent("memo.srt").path
        let byTitle = try await service.transcribeMemo(
            matching: "design sync", store: store, options: TranscriptionOptions(format: .srt, outPath: outPath)
        )
        #expect(byTitle.memoId == "42")
        #expect(byTitle.saved == [outPath])
        #expect(try String(contentsOfFile: outPath, encoding: .utf8).contains("Ship the memo command."))
        #expect(try Data(contentsOf: m4aURL) == originalBytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path).isEmpty)
    }

    @Test("Ambiguous --memo title fails with exit 10 and structured memo candidates preserving local false")
    func ambiguousMemoTitleFailsWithExit10AndStructuredCandidates() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-memo-ambig")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-memo-ambig-stage")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
        }

        let localURL = fixturesDir.appendingPathComponent("a.m4a")
        try Data("audio-bytes".utf8).write(to: localURL)

        let dateA = Date(timeIntervalSince1970: 1_750_000_000)
        let dateB = Date(timeIntervalSince1970: 1_750_100_000)
        let store = FixtureVoiceMemosStore(records: [
            VoiceMemoRecord(
                id: "101", title: "Weekly Standup 1", date: dateA, duration: 30.0,
                localAudioURL: localURL, localAudioSize: 11
            ),
            VoiceMemoRecord(
                id: "102", title: "Weekly Standup 2", date: dateB, duration: 45.0,
                localAudioURL: nil, localAudioSize: 0
            )
        ])
        let engine = RecordingFixtureEngine(output: RawTranscriptionOutput(text: "unused", duration: 1.0))
        let service = TranscriptionService(engine: engine, temporaryRoot: stagingRoot)

        do {
            _ = try await service.transcribeMemo(matching: "Weekly Standup", store: store)
            Issue.record("Expected ambiguous_target error for multiple matching titles")
        } catch let error as GrannyError {
            #expect(error.exitCode == .ambiguousTarget)
            #expect(error.code == "ambiguous_target")
            let candidates = try #require(error.candidates)
            #expect(candidates.count == 2)
            #expect(candidates.map(\.id) == ["101", "102"])

            let encoded = try GrannyJSON.encode(
                GrannyErrorEnvelope(error: error),
                preservingFalseFor: ["local"]
            )
            let raw = try JSONSerialization.jsonObject(with: encoded) as? [String: Any]
            let errObj = try #require(raw?["error"] as? [String: Any])
            let jsonCandidates = try #require(errObj["candidates"] as? [[String: Any]])
            #expect(jsonCandidates[0]["id"] as? String == "101")
            #expect(jsonCandidates[0]["title"] as? String == "Weekly Standup 1")
            #expect(jsonCandidates[0]["date"] is String)
            #expect(jsonCandidates[0]["duration"] as? Double == 30.0)
            #expect(jsonCandidates[0]["local"] as? Bool == true)
            #expect(jsonCandidates[1]["local"] as? Bool == false)
        }
        #expect(engine.prepareCount == 0)
    }

    @Test("Undownloaded or 0-byte Voice Memo fails with icloud_only before audio decode or engine prepare")
    func undownloadedMemoFailsWithICloudOnlyBeforeEngine() async throws {
        let fixturesDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-memo-cloud")
        let stagingRoot = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-memo-cloud-stage")
        defer {
            try? FileManager.default.removeItem(at: fixturesDir)
            try? FileManager.default.removeItem(at: stagingRoot)
        }

        let zeroByteURL = fixturesDir.appendingPathComponent("evicted.m4a")
        try Data().write(to: zeroByteURL)

        let store = FixtureVoiceMemosStore(records: [
            VoiceMemoRecord(id: "201", title: "Cloud Memo Missing", localAudioURL: nil, localAudioSize: nil),
            VoiceMemoRecord(id: "202", title: "Cloud Memo Zero", localAudioURL: zeroByteURL, localAudioSize: 0)
        ])
        let engine = RecordingFixtureEngine(output: RawTranscriptionOutput(text: "unused", duration: 1.0))
        let service = TranscriptionService(engine: engine, temporaryRoot: stagingRoot)

        for target in ["201", "202"] {
            do {
                _ = try await service.transcribeMemo(matching: target, store: store)
                Issue.record("Expected icloud_only for memo \(target)")
            } catch let error as GrannyError {
                #expect(error.code == "icloud_only")
            }
        }
        #expect(engine.prepareCount == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: stagingRoot.path).isEmpty)
    }

    @Test("CLI dynamically routes transcribe --memo through Permission Host while local files stay zero-permission")
    func cliRoutesTranscribeMemoThroughPermissionHostOnly() async throws {
        let binaryURL = try await AudioFixtureBuilder.locateGrannyExecutable(repoRoot: repoRoot)
        let helpRun = try await AudioFixtureBuilder.runProcess(
            executable: binaryURL, arguments: ["transcribe", "--help"]
        )
        #expect(helpRun.exitCode == 0)
        #expect(helpRun.stdout.contains("--memo"))

        let tempDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "granny-memo-cli-route")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var env = ProcessInfo.processInfo.environment
        env["GRANNY_APP_BUNDLE"] = tempDir.appendingPathComponent("MissingGranny.app").path
        env["HOME"] = tempDir.path

        let memoRun = try await AudioFixtureBuilder.runProcess(
            executable: binaryURL,
            arguments: ["transcribe", "--memo", "Design Sync"],
            environment: env
        )
        #expect(memoRun.exitCode == GrannyExitCode.permissionOrGuardBlocked.rawValue)
        let memoJSON = try JSONSerialization.jsonObject(with: Data(memoRun.stdout.utf8)) as? [String: Any]
        #expect((memoJSON?["error"] as? [String: Any])?["code"] as? String == "permission_host_missing")

        let badMedia = tempDir.appendingPathComponent("local.mkv")
        try Data("non-apple".utf8).write(to: badMedia)
        let localRun = try await AudioFixtureBuilder.runProcess(
            executable: binaryURL,
            arguments: ["transcribe", badMedia.path],
            environment: env
        )
        #expect(localRun.exitCode != GrannyExitCode.permissionOrGuardBlocked.rawValue)
        let localJSON = try JSONSerialization.jsonObject(with: Data(localRun.stdout.utf8)) as? [String: Any]
        #expect((localJSON?["error"] as? [String: Any])?["code"] as? String == "unsupported_media")

        let conflictRun = try await AudioFixtureBuilder.runProcess(
            executable: binaryURL,
            arguments: ["transcribe", "--memo", "42", badMedia.path, "--direct"],
            environment: env
        )
        #expect(conflictRun.exitCode == GrannyExitCode.usageError.rawValue)
    }
}

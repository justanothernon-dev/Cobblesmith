import Foundation
import SmithCore
import CobbleVoiceMemos
import SmithMLContract
import SmithTestSupport
import Testing

@Suite("Memo Transcription Unit")
struct MemoTranscriptionUnitTests {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func makeMemoAudio(in directory: URL, name: String = "memo.m4a") async throws -> URL {
        let url = directory.appendingPathComponent(name)
        try await AudioFixtureBuilder.writeSyntheticM4A(to: url, durationSeconds: 0.6)
        return url
    }

    private static func localRecord(
        id: String, uniqueId: String? = nil, title: String, audio: URL
    ) throws -> VoiceMemoRecord {
        let size = try Data(contentsOf: audio).count
        return VoiceMemoRecord(id: id, uniqueId: uniqueId, title: title, localAudioURL: audio, localAudioSize: size)
    }

    @Test("Exact normalized title wins over a longer title sharing its prefix")
    func exactTitleDisambiguatesPrefixCollision() async throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memo-unit-exact")
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = try await Self.makeMemoAudio(in: dir)
        let store = FixtureVoiceMemosStore(records: [
            try Self.localRecord(id: "7", title: "Standup 2", audio: audio),
            try Self.localRecord(id: "8", title: "Standup 20", audio: audio)
        ])
        let engine = RecordingFixtureEngine(output: RawTranscriptionOutput(text: "Invented words.", duration: 0.6))
        let service = TranscriptionService(engine: engine, temporaryRoot: dir)

        let item = try await service.transcribeMemo(matching: "  standup 2 ", store: store)
        #expect(item.memoId == "7")
        #expect(item.title == "Standup 2")

        await #expect(throws: SmithError.self) {
            _ = try await service.transcribeMemo(matching: "Standup", store: store)
        }
    }

    @Test("A cross-device uniqueId resolves to its recording")
    func uniqueIdResolvesRecording() async throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memo-unit-uuid")
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = try await Self.makeMemoAudio(in: dir)
        let store = FixtureVoiceMemosStore(records: [
            try Self.localRecord(id: "31", uniqueId: "UUID-INVENTED-31", title: "Garden Notes", audio: audio)
        ])
        let engine = RecordingFixtureEngine(output: RawTranscriptionOutput(text: "Plant tulips.", duration: 0.6))
        let service = TranscriptionService(engine: engine, temporaryRoot: dir)

        let item = try await service.transcribeMemo(matching: "UUID-INVENTED-31", store: store)
        #expect(item.memoId == "31")
        #expect(item.title == "Garden Notes")
        #expect(item.file == audio.path)
    }

    @Test("Long memo transcripts spill to cache and keep memoId and title in receipt and file")
    func longMemoTranscriptSpillsWithMemoMetadata() async throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memo-unit-spill")
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = try await Self.makeMemoAudio(in: dir)
        let cache = dir.appendingPathComponent("cache", isDirectory: true)
        let store = FixtureVoiceMemosStore(records: [try Self.localRecord(id: "55", title: "Long Talk", audio: audio)])
        let longText = String(repeating: "invented ", count: 1_000)
        let engine = RecordingFixtureEngine(output: RawTranscriptionOutput(text: longText, duration: 0.6))
        let service = TranscriptionService(engine: engine, temporaryRoot: dir)

        let receipt = try await service.transcribeMemo(
            matching: "55", store: store, options: TranscriptionOptions(cacheDirectoryURL: cache)
        )
        #expect(receipt.memoId == "55")
        #expect(receipt.title == "Long Talk")
        #expect(receipt.text == nil)
        #expect(receipt.characters == longText.count)
        let saved = try #require(receipt.saved?.first)
        let spilled = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: saved)))
        let json = try #require(spilled as? [String: Any])
        #expect(json["memoId"] as? String == "55")
        #expect(json["title"] as? String == "Long Talk")
        #expect(json["text"] as? String == longText)
    }

    @Test("Cancelling a memo transcription removes the decoded staging directory")
    func cancellationCleansStaging() async throws {
        let dir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memo-unit-cancel")
        let staging = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memo-unit-cancel-stage")
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: staging)
        }
        let audio = try await Self.makeMemoAudio(in: dir)
        let store = FixtureVoiceMemosStore(records: [try Self.localRecord(id: "9", title: "Slow", audio: audio)])
        let service = TranscriptionService(engine: HangingEngine(), temporaryRoot: staging)

        let task = Task { try await service.transcribeMemo(matching: "9", store: store) }
        var waited = 0
        while try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty, waited < 200 {
            try await Task.sleep(for: .milliseconds(25))
            waited += 1
        }
        #expect(try !FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
        #expect(try Data(contentsOf: audio).isEmpty == false)
    }

    @Test("CLI rejects --memo together with files, and neither, as usage errors before routing")
    func cliMemoAndFilesAreMutuallyExclusive() async throws {
        let binaryURL = try await AudioFixtureBuilder.locateCobbleExecutable(repoRoot: repoRoot)
        let tempDir = try AudioFixtureBuilder.makeTempDirectory(prefix: "cobble-memo-unit-cli")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        var env = ProcessInfo.processInfo.environment
        env["COBBLE_APP_BUNDLE"] = tempDir.appendingPathComponent("MissingCobblesmith.app").path
        env["HOME"] = tempDir.path
        let media = tempDir.appendingPathComponent("local.m4a")
        try Data("invented".utf8).write(to: media)

        for arguments in [["transcribe"], ["transcribe", "--memo", "Garden Notes", media.path]] {
            let run = try await AudioFixtureBuilder.runProcess(
                executable: binaryURL, arguments: arguments, environment: env
            )
            #expect(run.exitCode == SmithExitCode.usageError.rawValue)
            let json = try JSONSerialization.jsonObject(with: Data(run.stdout.utf8)) as? [String: Any]
            #expect((json?["error"] as? [String: Any])?["code"] as? String == "usage_error")
        }

        let memoOnly = try await AudioFixtureBuilder.runProcess(
            executable: binaryURL, arguments: ["transcribe", "--memo", "Garden Notes"], environment: env
        )
        #expect(memoOnly.exitCode == SmithExitCode.permissionOrGuardBlocked.rawValue)
    }
}

/// Engine whose transcription waits until its task is cancelled.
private struct HangingEngine: TranscriptionEngine {
    func prepare(configuration: EngineConfiguration) async throws {}

    func transcribe(
        stagedPCMURL: URL,
        duration: Double,
        configuration: EngineConfiguration
    ) async throws -> RawTranscriptionOutput {
        try await Task.sleep(for: .seconds(60))
        return RawTranscriptionOutput(text: "", duration: duration)
    }
}

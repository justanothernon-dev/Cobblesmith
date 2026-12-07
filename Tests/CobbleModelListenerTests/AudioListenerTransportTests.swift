import CobbleAudioRuntime
import CobbleMLModels
import CobbleModelListener
import Foundation
import SmithCore
import SmithMLContract
import Testing

@Suite("Audio transport: Model Listener first, one-shot cobble-ml otherwise")
struct AudioListenerTransportTests {
    private static let fallback = PermissionHostOneShotResult(
        exitCode: 0, stdout: Data(#"{"results":["one-shot"]}"#.utf8)
    )

    /// A listener whose audio handlers are stand-ins that record what they were asked.
    private struct Fixture {
        let handle: ModelListenerHandle
        let spoken: SharedBox<[ListenerSpeechInput]>
        let uploads: SharedBox<[ListenerTranscribeInput]>
        let subprocessRuns = SharedBox(0)
        let directory: URL

        var baseURL: URL? { URL(string: "http://127.0.0.1:\(handle.port)") }

        static func start(speechFailure: SmithError? = nil) async throws -> Fixture {
            let spoken = SharedBox<[ListenerSpeechInput]>([])
            let uploads = SharedBox<[ListenerTranscribeInput]>([])
            let pcm = SynthesizedPCM(samples: [Float](repeating: 0.1, count: 4_800), sampleRate: 24_000)
            let server = ModelListenerServer(
                embeddings: TextEmbeddingService { StubEmbeddingBackend(received: .init([])) },
                configuration: ModelListenerConfiguration(idleTimeout: .seconds(60)),
                speechHandler: { input in
                    spoken.update { $0.append(input) }
                    if let speechFailure { throw speechFailure }
                    return try AudioFormatEncoder.encode(pcm, format: input.responseFormat ?? "wav")
                },
                transcribeHandler: { input in
                    uploads.update { $0.append(input) }
                    return try JSONEncoder().encode(ListenerTranscriptionReply(
                        text: "spoken note", durationSeconds: 2,
                        segments: [TranscriptSegment(start: 0, end: 2, text: "spoken note")],
                        words: [TranscriptWord(word: "spoken", start: 0, end: 1)]
                    ))
                }
            )
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("cbl-audio-transport-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return Fixture(
                handle: try await server.start(port: 0), spoken: spoken, uploads: uploads, directory: directory
            )
        }

        func speech(listener: Bool = true) -> SpeechTransport {
            SpeechTransport(listenerBaseURL: listener ? baseURL : nil) { [subprocessRuns] in
                subprocessRuns.update { $0 += 1 }
                return AudioListenerTransportTests.fallback
            }
        }

        func transcription(listener: Bool = true) -> TranscriptionTransport {
            TranscriptionTransport(listenerBaseURL: listener ? baseURL : nil) { [subprocessRuns] in
                subprocessRuns.update { $0 += 1 }
                return AudioListenerTransportTests.fallback
            }
        }

        func clip() throws -> URL {
            let url = directory.appendingPathComponent("clip.wav")
            try Data("RIFF-stub-bytes".utf8).write(to: url)
            return url
        }

        func stop() async {
            await handle.shutdown()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func firstResult(_ result: PermissionHostOneShotResult) throws -> [String: Any] {
        let document = try #require(try JSONSerialization.jsonObject(with: result.stdout) as? [String: Any])
        return try #require((document["results"] as? [[String: Any]])?.first)
    }

    @Test("cobble speak: an installed listener synthesizes, cobble writes the file, and no cobble-ml starts")
    func speakUsesTheListener() async throws {
        let fixture = try await Fixture.start()
        let out = fixture.directory.appendingPathComponent("nested/reply.caf")
        let request = SpeakRequest(text: "hello there", voice: "default", format: .caf, outputURL: out)

        let result = try await fixture.speech().speak(request)
        let receipt = try Self.firstResult(result)
        let written = try Data(contentsOf: out)
        #expect(result.exitCode == 0)
        #expect(written.prefix(4) == Data("caff".utf8))
        #expect(receipt["path"] as? String == out.path)
        #expect(receipt["format"] as? String == "caf")
        #expect(receipt["model"] as? String == "phonon31m")
        #expect(receipt["voice"] as? String == "default")
        #expect(receipt["bytes"] as? Int == written.count)
        #expect((receipt["durationSeconds"] as? Double ?? 0) > 0.1)
        #expect(fixture.spoken.value == [ListenerSpeechInput(
            input: "hello there", model: "phonon31m", voice: "default", responseFormat: "caf"
        )])
        #expect(fixture.subprocessRuns.value == 0)
        await fixture.stop()
    }

    @Test("cobble speak falls back to one-shot cobble-ml without a listener, offline, unreachable, or on 501")
    func speakFallsBackToSubprocess() async throws {
        let fixture = try await Fixture.start()
        let out = fixture.directory.appendingPathComponent("reply.wav")
        let request = SpeakRequest(text: "hi", outputURL: out)
        #expect(try await fixture.speech(listener: false).speak(request) == Self.fallback)
        let offline = SpeakRequest(text: "hi", offline: true, outputURL: out)
        #expect(try await fixture.speech().speak(offline) == Self.fallback)
        #expect(fixture.spoken.value.isEmpty)
        await fixture.handle.shutdown()
        #expect(try await fixture.speech().speak(request) == Self.fallback)
        #expect(fixture.subprocessRuns.value == 3)
        await fixture.stop()

        let untraited = try await Fixture.start(speechFailure: SmithError(
            code: "capability_not_built", message: "No speech model.", exitCode: .usageError
        ))
        let reply = try await ListenerHTTP.send(
            port: untraited.handle.port, path: "/v1/audio/speech", body: #"{"input":"hi"}"#
        )
        #expect(reply.status == 501)
        #expect(try await untraited.speech().speak(request) == Self.fallback)
        #expect(untraited.subprocessRuns.value == 1)
        #expect(!FileManager.default.fileExists(atPath: out.path))
        await untraited.stop()
    }

    @Test("cobble speak refuses a protected Apple container before any audio is made")
    func speakRefusesProtectedDestination() async throws {
        let fixture = try await Fixture.start()
        let protected = SmithPaths.homeDirectoryURL()
            .appendingPathComponent("Library/Group Containers/group.example.invented/reply.wav")
        await #expect {
            try await fixture.speech().speak(SpeakRequest(text: "hi", outputURL: protected))
        } throws: { error in
            (error as? SmithError)?.code == "overwrite_refused"
        }
        #expect(fixture.spoken.value.isEmpty && fixture.subprocessRuns.value == 0)
        await fixture.stop()
    }

    @Test("Plain cobble transcribe: the listener transcribes and cobble shapes the result and export")
    func transcribeUsesTheListener() async throws {
        let fixture = try await Fixture.start()
        let clip = try fixture.clip()

        let inline = try await fixture.transcription().transcribe(
            .files([clip]), options: TranscriptionOptions(includeWords: true)
        )
        let item = try Self.firstResult(inline)
        #expect(item["file"] as? String == clip.path)
        #expect(item["text"] as? String == "spoken note")
        #expect(item["duration"] as? Double == 2)
        #expect((item["words"] as? [[String: Any]])?.count == 1)
        #expect(item["segments"] == nil)
        let upload = try #require(fixture.uploads.value.first)
        #expect(upload.audioBytes == Data("RIFF-stub-bytes".utf8))
        #expect(upload.filename == "audio.wav")
        #expect(upload.responseFormat == "verbose_json")

        let exported = fixture.directory.appendingPathComponent("clip.txt")
        let saved = try await fixture.transcription().transcribe(
            .resolved(clip, source: TranscriptionSourceLabel(memoId: "memo-1", title: "Standup"), protectedRoots: []),
            options: TranscriptionOptions(format: .txt, outPath: exported.path)
        )
        let receipt = try Self.firstResult(saved)
        #expect(receipt["memoId"] as? String == "memo-1")
        #expect((receipt["saved"] as? [String])?.count == 1)
        #expect(receipt["text"] == nil)
        #expect(try String(contentsOf: exported, encoding: .utf8).contains("spoken note"))
        #expect(fixture.subprocessRuns.value == 0)
        await fixture.stop()
    }

    @Test("cobble transcribe stays one-shot for --diarize, --offline, a missing file, or no reachable listener")
    func transcribeFallsBackToSubprocess() async throws {
        let fixture = try await Fixture.start()
        let clip = try fixture.clip()
        let missing = fixture.directory.appendingPathComponent("missing.wav")
        let transport = fixture.transcription()

        #expect(try await transport.transcribe(.files([clip]), options: .init(diarize: true)) == Self.fallback)
        #expect(try await transport.transcribe(.files([clip]), options: .init(offline: true)) == Self.fallback)
        #expect(try await transport.transcribe(.files([clip, missing]), options: .init()) == Self.fallback)
        #expect(try await fixture.transcription(listener: false).transcribe(.files([clip]), options: .init())
            == Self.fallback)
        #expect(fixture.uploads.value.isEmpty)
        await fixture.handle.shutdown()
        #expect(try await transport.transcribe(.files([clip]), options: .init()) == Self.fallback)
        #expect(fixture.subprocessRuns.value == 5)
        await fixture.stop()
    }

    @Test("A listener built from another commit is refused for speech and transcription")
    func commitMismatchIsRefused() async throws {
        let fixture = try await Fixture.start()
        let clip = try fixture.clip()
        let speech = SpeechTransport(listenerBaseURL: fixture.baseURL, expectedCommit: "0ther") { Self.fallback }
        let transcription = TranscriptionTransport(
            listenerBaseURL: fixture.baseURL, expectedCommit: "0ther"
        ) { Self.fallback }
        let isMismatch: @Sendable (any Error) -> Bool = { ($0 as? SmithError)?.code == "ml_version_mismatch" }
        await #expect {
            try await speech.speak(SpeakRequest(
                text: "hi", outputURL: fixture.directory.appendingPathComponent("reply.wav")
            ))
        } throws: { isMismatch($0) }
        await #expect {
            try await transcription.transcribe(.files([clip]), options: .init())
        } throws: { isMismatch($0) }
        #expect(fixture.spoken.value.isEmpty && fixture.uploads.value.isEmpty)
        await fixture.stop()
    }

    @Test("Audio routes refuse path-like fields, a missing file part, and a streamed body over 100 MB")
    func audioRoutesRefuseBadRequests() async throws {
        let fixture = try await Fixture.start()
        let port = fixture.handle.port
        for field in ["file", "path"] {
            let reply = try await ListenerHTTP.send(
                port: port, path: "/v1/audio/speech", body: #"{"input":"hi","\#(field)":"/tmp/in.txt"}"#
            )
            #expect(reply.status == 400)
            #expect(((try reply.json())["error"] as? [String: Any])?["code"] as? String == "unknown_field")
        }
        let unknownModel = try await ListenerHTTP.send(
            port: port, path: "/v1/audio/speech", body: #"{"input":"hi","model":"other-voice"}"#
        )
        #expect(unknownModel.status == 404)

        let url = try #require(URL(string: "http://127.0.0.1:\(port)/v1/audio/transcriptions"))
        var noFile = URLRequest(url: url)
        noFile.httpMethod = "POST"
        noFile.setValue("multipart/form-data; boundary=B", forHTTPHeaderField: "Content-Type")
        noFile.httpBody = Data("--B\r\nContent-Disposition: form-data; name=\"language\"\r\n\r\nen\r\n--B--\r\n".utf8)
        let (_, noFileResponse) = try await URLSession(configuration: .ephemeral).data(for: noFile)
        #expect((noFileResponse as? HTTPURLResponse)?.statusCode == 400)

        // A body stream carries no Content-Length, so only the limit on the collected body can stop it.
        var streamed = URLRequest(url: url)
        streamed.httpMethod = "POST"
        streamed.setValue("multipart/form-data; boundary=B", forHTTPHeaderField: "Content-Type")
        streamed.httpBodyStream = InputStream(data: Data(count: ModelListenerEndpoint.maxAudioUploadBytes + 1))
        let (_, streamedResponse) = try await URLSession(configuration: .ephemeral).data(for: streamed)
        #expect((streamedResponse as? HTTPURLResponse)?.statusCode == 413)
        #expect(fixture.spoken.value.isEmpty && fixture.uploads.value.isEmpty)
        await fixture.stop()
    }
}

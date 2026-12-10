@testable import CobbleMLRuntime
import Foundation
import SmithCore
import SmithMLContract
import Testing

@Suite("Mach Model Listener")
struct ModelListenerXPCIntegrationTests {
    @Test("Health, speech bytes and transcription timing survive anonymous XPC")
    func wireRoundTrip() async throws {
        let fixture = try ListenerFixture()
        defer { fixture.server.stop() }
        let client = fixture.client
        let health = try await client.request(.health, [String: String](), as: ListenerHealth.self).0
        #expect(health.commit == SmithCore.buildCommit && health.status == "ok")
        let speech = ListenerSpeakRequest(text: "hello", model: .standard, voice: nil,
                                          format: .wav, offline: true)
        let (meta, bytes) = try await client.request(.speak, speech, as: ListenerSpeakReply.self)
        #expect(meta.voice == "voice" && meta.format == .wav)
        #expect(bytes?.prefix(4) == Data("RIFF".utf8))
        let apple = ListenerSpeakRequest(text: "hello", model: .apple, voice: nil, format: .wav, offline: true)
        await #expect { try await client.request(.speak, apple, as: ListenerSpeakReply.self) } throws: {
            ($0 as? SmithError)?.exitCode == .usageError
        }
        let input = ListenerTranscribeRequest(filenameHint: "clip.wav", offline: true)
        let (raw, _) = try await client.request(.transcribe, input, audio: Data([1, 2, 3]),
                                                as: RawTranscriptionOutput.self)
        #expect(raw == FixtureTranscriber.raw)
    }

    @Test("Client-side peer mismatch fails closed before accepting a reply")
    func rejectsServer() async throws {
        let received = SharedBox<[String]>([])
        let fixture = try ListenerFixture(service: .init { StubEmbeddingBackend(received: received) },
                                          clientRequirement: "never")
        defer { fixture.server.stop() }
        await #expect { try await fixture.client.embed() } throws: {
            ($0 as? SmithError)?.code == "listener_peer_untrusted"
        }
        #expect(received.value.isEmpty)
    }

    @Test("Server-side peer mismatch rejects the peer before accepting work")
    func rejectsClient() async throws {
        let received = SharedBox<[String]>([])
        let fixture = try ListenerFixture(service: .init { StubEmbeddingBackend(received: received) },
                                          serverRequirement: "never")
        defer { fixture.server.stop() }
        await #expect { try await fixture.client.embed() } throws: {
            ($0 as? SmithError)?.code == "ml_listener_unreachable" && ($0 as? SmithError)?.retrySafe == true
        }
        #expect(received.value.isEmpty && fixture.healthCalls.value == 0)
    }

    @Test("Disconnect removes queued and running work while health remains available")
    func cancelsBoth() async throws {
        let backend = SlowBackend(delay: .seconds(20))
        let fixture = try ListenerFixture(service: .init { backend })
        defer { fixture.server.stop() }
        let first = Task { try await fixture.client.embed("first") }
        defer { first.cancel() }
        try await eventually { backend.started.value == 1 }
        let second = Task { try await fixture.client.embed("second") }
        defer { second.cancel() }
        try await eventually { fixture.activity.inFlight == 2 }
        _ = try await fixture.client.healthJSON()
        second.cancel()
        try await eventually { fixture.activity.inFlight == 1 }
        first.cancel()
        try await eventually { fixture.activity.inFlight == 0 }
        #expect(backend.started.value == 1 && backend.cancelled.value == 1)
    }
}

func eventually(_ predicate: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !(await predicate()) {
        guard ContinuousClock.now < deadline else { throw SmithError(code: "test_timeout", message: "Timed out.") }
        try await Task.sleep(for: .milliseconds(10))
    }
}

struct SlowBackend: TextEmbeddingBackend {
    let modelID = "fixture"
    let delay: Duration
    let started = SharedBox(0)
    let cancelled = SharedBox(0)

    func embed(texts: [String]) async throws -> EmbeddedTextBatch {
        started.update { $0 += 1 }
        do { try await Task.sleep(for: delay) } catch {
            cancelled.update { $0 += 1 }
            throw error
        }
        return EmbeddedTextBatch(modelID: modelID, vectors: [[1]], promptTokens: 1)
    }
}

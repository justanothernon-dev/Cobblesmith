import Foundation
import SmithCore
import SmithMLContract
import Testing

struct AudioListenerTransportTests {
    @Test("Diarization and audio over 100 MB bypass listener admission")
    func oneShotExceptions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("clip.wav")
        try Data([1]).write(to: url)
        let calls = SharedBox(0)
        let transport = TranscriptionTransport(listener: { throw ModelListenerXPC.untrusted },
                                               rawFallback: { _, _ in throw ModelListenerXPC.untrusted }, subprocess: {
            calls.update { $0 += 1 }
            return PermissionHostOneShotResult(exitCode: 0)
        })
        _ = try await transport.transcribe(.files([url]), options: .init(diarize: true))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(ModelListenerXPC.maxAudioBytes + 1))
        try handle.close()
        _ = try await transport.transcribe(.files([url]), options: .init())
        #expect(calls.value == 2)
    }
}

extension AudioListenerTransportTests {
    @Test("Only invalid and timed-out admission or a missing capability invoke the one-shot")
    func fallbackTable() async throws {
        for behavior in [WireBehavior.invalid, .silent, .capability] {
            let wire = ScriptedWire(behavior)
            let count = SharedBox(0)
            let transport = SpeechTransport(client: wire.client) {
                count.update { $0 += 1 }
                return PermissionHostOneShotResult(exitCode: 5)
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let result = try await transport.speak(.init(text: "hello", outputURL: url))
            #expect(count.value == 1 && result.exitCode == 5)
            #expect(wire.events.value == (behavior == .capability ? ["health", "speak"] : ["health"]))
        }
    }

    @Test("Admitted interruptions re-admit once and preserve retry safety on repeated failure")
    func interruption() async throws {
        let once = ScriptedWire(.interruptOnce)
        _ = try await once.client.embed()
        #expect(once.events.value == ["health", "embed", "health", "embed"])
        let twice = ScriptedWire(.interruptAlways)
        await #expect { try await twice.client.embed() } throws: {
            ($0 as? SmithError)?.code == "ml_listener_unreachable" && ($0 as? SmithError)?.retrySafe == true
        }
        #expect(twice.events.value == once.events.value)
    }

    @Test("Admission and compute both check commit before accepting an incompatible body", arguments: [true, false])
    func mismatchedCommit(duringAdmission: Bool) async throws {
        let wire = ScriptedWire(duringAdmission ? .oldHealth : .oldCompute)
        await #expect { try await wire.client.embed() } throws: { ($0 as? SmithError)?.code == "ml_version_mismatch" }
        #expect(wire.events.value == (duringAdmission ? ["health"] : ["health", "embed"]))
    }

    @Test("Compilation backoff retries within the compute deadline")
    func compilingBackoff() async throws {
        let wire = ScriptedWire(.compilingOnce)
        let start = ContinuousClock.now
        _ = try await wire.client.embed()
        #expect(start.duration(to: .now) >= .seconds(1))
        #expect(wire.events.value == ["health", "embed", "embed"])
        let slow = ScriptedWire(.compilingForever)
        await #expect { try await slow.client.embed() } throws: { ($0 as? SmithError)?.code == "ml_listener_timeout" }
        #expect(slow.events.value == ["health", "embed"])
    }
}

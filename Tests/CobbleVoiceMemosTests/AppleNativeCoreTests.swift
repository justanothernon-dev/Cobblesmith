import AVFoundation
import Foundation
import FoundationModels
import SmithCore
import Testing
@testable import SmithMLContract

/// Delivers a scripted set of synthesizer events.
private final class ScriptedSpeechSource: SpeechBufferSource, @unchecked Sendable {
    private let events: [SpeechBufferEvent]
    private let lock = NSLock()
    private var stops = 0

    init(_ events: [SpeechBufferEvent]) {
        self.events = events
    }

    var stopCount: Int { lock.withLock { stops } }

    func start(_ deliver: @escaping @Sendable (SpeechBufferEvent) -> Void) {
        events.forEach(deliver)
    }

    func stop() {
        lock.withLock { stops += 1 }
    }
}

@Suite("Apple-native core without a model download")
struct AppleNativeCoreTests {
    @Suite("Apple system voice synthesis")
    struct Synthesis {
        private static let chunk = SpeechBufferEvent.samples([0.1, 0.2], sampleRate: 22_050)

        @Test func collectsAudioUpToTheFirstEndMarker() async throws {
            let source = ScriptedSpeechSource([Self.chunk, Self.chunk, .end, Self.chunk, .end])
            let pcm = try await AppleSpeechSynthesisEngine.collect(from: source)
            #expect(pcm == SynthesizedPCM(samples: [0.1, 0.2, 0.1, 0.2], sampleRate: 22_050))
            #expect(source.stopCount == 0)
        }

        @Test func watchdogStopsASilentSynthesizer() async {
            let source = ScriptedSpeechSource([Self.chunk])
            let error = await #expect(throws: SmithError.self) {
                try await AppleSpeechSynthesisEngine.collect(from: source, timeout: .milliseconds(30))
            }
            #expect(error?.code == "speech_synthesis_failed")
            #expect(source.stopCount == 1)
        }

        @Test func cancellationStopsTheSynthesizer() async {
            let source = ScriptedSpeechSource([Self.chunk])
            let task = Task { try await AppleSpeechSynthesisEngine.collect(from: source) }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(source.stopCount == 1)
        }

        @Test(arguments: [false, true])
        func downmixesStereoFloatToMono(interleaved: Bool) throws {
            let format = try #require(AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 22_050, channels: 2, interleaved: interleaved
            ))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2))
            buffer.frameLength = 2
            let data = try #require(buffer.floatChannelData)
            for (frame, pair) in [(Float(1), Float(0)), (0.5, -0.5)].enumerated() {
                if interleaved {
                    data[0][frame * 2] = pair.0
                    data[0][frame * 2 + 1] = pair.1
                } else {
                    data[0][frame] = pair.0
                    data[1][frame] = pair.1
                }
            }
            #expect(AppleSpeechSynthesisEngine.monoSamples(from: buffer) == [0.5, 0])
        }

        @Test func copiesInt16SamplesAsFloat() throws {
            let format = try #require(AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: 22_050, channels: 1, interleaved: false
            ))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2))
            buffer.frameLength = 2
            let data = try #require(buffer.int16ChannelData)
            data[0][0] = Int16.max
            data[0][1] = 0
            #expect(AppleSpeechSynthesisEngine.monoSamples(from: buffer) == [1, 0])
        }

        @Test func resolvesVoicesByIdentifierOrNameAndListsThemOnAMiss() throws {
            let installed = [
                AppleSpeechSynthesisEngine.Voice(identifier: "voice.one", name: "Alder"),
                AppleSpeechSynthesisEngine.Voice(identifier: "voice.two", name: "Birch")
            ]
            #expect(try AppleSpeechSynthesisEngine.resolveVoice(nil, installed: installed) == nil)
            #expect(try AppleSpeechSynthesisEngine.resolveVoice("voice.two", installed: installed) == "voice.two")
            #expect(try AppleSpeechSynthesisEngine.resolveVoice("aLDER", installed: installed) == "voice.one")
            let error = #expect(throws: SmithError.self) {
                try AppleSpeechSynthesisEngine.resolveVoice("Cedar", installed: installed)
            }
            #expect(error?.code == "voice_not_found")
            #expect(error?.exitCode == .usageError)
            #expect(error?.payload.hint?.contains("Alder, Birch") == true)
        }

        @Test func refusesAProtectedDestinationBeforeSpeaking() async {
            let url = SmithPaths.homeDirectoryURL()
                .appendingPathComponent("Library/Group Containers/group.example.invented/reply.wav")
            let error = await #expect(throws: SmithError.self) {
                try await AppleSpeechSynthesisEngine().speak(SpeakRequest(text: "hi", model: .apple, outputURL: url))
            }
            #expect(error?.code == "overwrite_refused")
        }

        @Test(.enabled(if: ProcessInfo.processInfo.environment["COBBLE_LIVE_APPLE_TESTS"] == "1"))
        func liveSystemVoiceWritesAudio() async throws {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("cbl-say-\(UUID().uuidString).caf")
            defer { try? FileManager.default.removeItem(at: url) }
            let receipt = try await AppleSpeechSynthesisEngine().speak(
                SpeakRequest(text: "Gate B12 is open.", model: .apple, format: .caf, outputURL: url)
            )
            #expect(receipt.durationSeconds > 0.3 && receipt.bytes > 0)
        }
    }

    @Suite("Apple Foundation Models classification")
    struct Classification {
        private static func choices() throws -> ClassifyOptionSet {
            try ClassifyOptionSet.parse(#"{"note":"Personal note","receipt":"Payment receipt"}"#, kind: .choice)
        }

        @Test func putsDescriptionsInInstructionsAndKeysInTheSchema() async throws {
            let query = AppleFoundationClassifyEngine.query(
                options: try Self.choices(), question: "What is this?", text: "Total 4.00", imageURL: nil
            )
            #expect(query.choices == ["note", "receipt"])
            #expect(query.instructions.contains("Question: What is this?"))
            #expect(query.instructions.contains("- receipt: Payment receipt"))
            let encoded = try JSONEncoder().encode(AppleFoundationClassifyEngine.schema(choices: query.choices))
            let schema = String(bytes: encoded, encoding: .utf8) ?? ""
            #expect(schema.contains("receipt") && schema.contains("note"))
        }

        @Test func answersWithTheWinnerAndOmitsDecisionOnlyFields() async throws {
            let engine = AppleFoundationClassifyEngine { _ in "receipt" }
            let result = try await engine.classify(
                options: try Self.choices(), question: nil, text: "Total 4.00", imageURL: nil
            )
            let encoded = try JSONEncoder().encode(result)
            let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            #expect(Set(object.keys) == ["kind", "engine", "winner"])
            #expect(object["engine"] as? String == "apple")
        }

        @Test func mapsModelErrorsToThreeCodes() {
            let cases: [(any Error, String)] = [
                (LanguageModelError.contextSizeExceeded(.init(contextSize: 1, tokenCount: 2, debugDescription: "")),
                 "input_too_long"),
                (LanguageModelError.guardrailViolation(.init(debugDescription: "")), "classification_refused"),
                (LanguageModelError.refusal(.init(explanation: "", debugDescription: "")), "classification_refused"),
                (LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "")),
                 "apple_foundation_model_unavailable"),
                (CocoaError(.fileReadUnknown), "apple_foundation_model_unavailable")
            ]
            for (error, code) in cases {
                let mapped = AppleFoundationClassifyEngine.mapped(error) as? SmithError
                #expect(mapped?.code == code)
                #expect(mapped?.payload.remediation?.contains("--engine d3") == true)
            }
        }

        @Test func cancellationAndInputErrorsPassThrough() async throws {
            #expect(AppleFoundationClassifyEngine.mapped(CancellationError()) is CancellationError)
            let engine = AppleFoundationClassifyEngine { _ in
                Issue.record("An unreadable image never reaches the model.")
                return ""
            }
            let error = await #expect(throws: SmithError.self) {
                try await engine.classify(
                    options: try Self.choices(), question: nil, text: "",
                    imageURL: URL(fileURLWithPath: "/nonexistent/image.png")
                )
            }
            #expect(error?.code == "image_unreadable")
        }

        @Test(.enabled(if: ProcessInfo.processInfo.environment["COBBLE_LIVE_APPLE_TESTS"] == "1"))
        func liveModelPicksAnOption() async throws {
            let result = try await AppleFoundationClassifyEngine().classify(
                options: try Self.choices(), question: nil,
                text: "Coffee 4.00, tax 0.36, total 4.36. Paid by card.", imageURL: nil
            )
            #expect(result.winner == "receipt")
        }
    }
}

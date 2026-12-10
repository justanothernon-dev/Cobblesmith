@testable import CobbleMLRuntime
import CoreGraphics
import SmithCore
@preconcurrency import XPC
import Foundation
import SmithMLContract
import Synchronization
import Testing

/// A stand-in embedding model that records what it is asked to embed and returns one fixed vector per text.
struct StubEmbeddingBackend: TextEmbeddingBackend {
    let modelID = ModelManifest.embeddingGemma2TextModelID
    let received: SharedBox<[String]>
    var windowed = false

    func embed(texts: [String]) async throws -> EmbeddedTextBatch {
        received.update { $0.append(contentsOf: texts) }
        return EmbeddedTextBatch(
            modelID: modelID, vectors: texts.map { _ in [0.25, 0.5, 0.75] }, promptTokens: texts.count * 3,
            windowed: windowed
        )
    }
}

/// A value a test and the code under test both hold, such as a call counter.
final class SharedBox<Value: Sendable>: Sendable {
    private let storage: Mutex<Value>

    init(_ value: Value) {
        storage = Mutex(value)
    }

    var value: Value {
        storage.withLock { $0 }
    }

    func update(_ change: (inout Value) -> Void) {
        storage.withLock { change(&$0) }
    }
}

struct FixtureClassifier: WarmD3Classifying {
    var bucketIdleTimes: [D3BucketID: Duration] { [:] }
    func evictExpiredBuckets() async {}
    func classify(_ request: D3ClassifyRequest, image: CGImage?) async throws -> ClassifyResult {
        ClassifyResult(kind: request.options.kind, winner: request.options.optionKeys.first,
                       probabilities: [:], bucket: "test", modelRevision: "fixture")
    }
}

struct FixtureTranscriber: FileTranscriptionEngine {
    static let raw = RawTranscriptionOutput(text: "hello", duration: 1,
        words: [.init(word: "hello", start: 0.2, end: 1)],
        segments: [.init(start: 0.2, end: 1, text: "hello")])

    func prepare(configuration: EngineConfiguration) async throws {}
    func transcribe(stagedPCMURL: URL, duration: Double, configuration: EngineConfiguration) throws
        -> RawTranscriptionOutput { try transcribe(fileAt: stagedPCMURL, configuration: configuration) }

    func transcribe(fileAt url: URL, configuration: EngineConfiguration) throws -> RawTranscriptionOutput {
        #expect(configuration.offline)
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
        return Self.raw
    }
}

/// Keeps the anonymous endpoint alive while the client creates independent peer connections.
struct ListenerFixture {
    let server: ModelListenerXPCServer
    let client: ModelListenerXPCClient
    let healthCalls = SharedBox(0)
    let activity: ListenerActivity

    init(service: TextEmbeddingService = .init { StubEmbeddingBackend(received: .init([])) },
         serverRequirement: String? = nil, clientRequirement: String? = nil,
         timeout: Duration? = .seconds(10)) throws {
        let listener = xpc_connection_create(nil, nil)
        activity = ListenerActivity()
        let audio = LiveListenerAudio(lane: service.lane, engine: FixtureTranscriber(),
                                      loadedModelIDs: { [healthCalls] in
                                          healthCalls.update { $0 += 1 }
                                          return []
                                      }, synthesize: {
            #expect($0.offline && $0.kokoroFolded)
            return SynthesizedSpeech(pcm: .init(samples: [0, 0], sampleRate: 24_000), model: $0.model, voice: "voice")
        })
        server = ModelListenerXPCServer(listener: listener, peerRequirement: serverRequirement,
                                        idleTimeout: .seconds(60), embeddings: service,
                                        classifier: ListenerClassifier(lane: service.lane) { FixtureClassifier() },
                                        audio: audio, activity: activity)
        server.start()
        let endpoint = xpc_endpoint_create(listener)
        client = ModelListenerXPCClient(computeTimeout: timeout) {
            let peer = xpc_connection_create_from_endpoint(endpoint)
            if let clientRequirement, xpc_connection_set_peer_code_signing_requirement(peer, clientRequirement) != 0 {
                throw ModelListenerXPC.untrusted
            }
            return peer
        }
    }
}

extension ModelListenerXPCClient {
    func embed(_ text: String = "example", offline: Bool = false) async throws -> EmbeddedTextBatch {
        try await request(.embed, ListenerEmbedRequest(texts: [text], offline: offline), as: EmbeddedTextBatch.self).0
    }
}

enum WireBehavior {
    case invalid, silent, capability, interruptOnce, interruptAlways, oldHealth, oldCompute
    case compilingOnce, compilingForever
}

/// Supplies libxpc reply values at the send boundary for launchd races and remote build skew.
struct ScriptedWire {
    let events = SharedBox<[String]>([])
    let client: ModelListenerXPCClient

    init(_ behavior: WireBehavior) {
        client = ModelListenerXPCClient(
            readiness: .milliseconds(200),
            computeTimeout: behavior == .compilingForever ? .milliseconds(200) : .seconds(5),
            send: { [events] _, message, reply in
                guard let raw = xpc_dictionary_get_string(message, ModelListenerXPC.opKey) else { return }
                let name = String(cString: raw)
                events.update { $0.append(name) }
                let first = events.value.count { $0 == name } == 1
                let mode = Self.effective(behavior, first: first)
                switch (mode, name) {
                case (.invalid, _): reply(XPC_ERROR_CONNECTION_INVALID)
                case (.silent, _): break
                case (.oldHealth, "health"), (.oldCompute, "embed"):
                    reply(Self.dictionary(Data(#"{"commit":"other","body":"incompatible"}"#.utf8)))
                case (_, "health"):
                    let health = ListenerHealth(status: "ok", version: "1", commit: SmithCore.buildCommit,
                                                pid: 42, uptimeSeconds: 1, residentBytes: 0, idleSecondsRemaining: 60,
                                                traits: [], compilingModels: [], loadedModels: [])
                    reply(Self.success(health))
                case (.capability, _): reply(Self.error("capability_not_built"))
                case (.interruptAlways, _): reply(XPC_ERROR_CONNECTION_INTERRUPTED)
                case (.compilingForever, _): reply(Self.error("model_compiling"))
                default: reply(Self.success(EmbeddedTextBatch(modelID: "fixture", vectors: [[1]], promptTokens: 1)))
                }
            },
            connect: { xpc_connection_create(nil, nil) }
        )
    }

    private static func effective(_ behavior: WireBehavior, first: Bool) -> WireBehavior {
        switch behavior {
        case .interruptOnce where first: .interruptAlways
        case .compilingOnce where first: .compilingForever
        default: behavior
        }
    }

    private static func success(_ body: some Codable & Sendable) -> xpc_object_t {
        let envelope = ListenerReplyEnvelope(commit: SmithCore.buildCommit, body: body, error: nil)
        return dictionary((try? JSONEncoder().encode(envelope)) ?? Data())
    }

    private static func error(_ code: String) -> xpc_object_t {
        let wire = ListenerWireError(code: code, message: code, exitCode: 5, remediation: nil, retrySafe: nil,
                                     retryAfterSeconds: 1)
        let envelope = ListenerReplyEnvelope<Bool>(commit: SmithCore.buildCommit, body: nil, error: wire)
        return dictionary((try? JSONEncoder().encode(envelope)) ?? Data())
    }

    private static func dictionary(_ json: Data) -> xpc_object_t {
        let reply = xpc_dictionary_create_empty()
        ModelListenerXPC.setData(json, key: ModelListenerXPC.payloadKey, in: reply)
        return reply
    }
}

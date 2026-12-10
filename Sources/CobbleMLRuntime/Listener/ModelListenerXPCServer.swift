import Darwin
import Foundation
import SmithCore
import SmithMLContract
import Synchronization
@preconcurrency import XPC

package final class ModelListenerXPCServer: Sendable {
    private let listener: xpc_connection_t
    private let peerRequirement: String?
    private let idleTimeout: Duration
    private let embeddings: TextEmbeddingService
    private let classifier: ListenerClassifier
    private let audio: LiveListenerAudio
    private let activity: ListenerActivity
    private let peers = Mutex<[ObjectIdentifier: ListenerPeer]>([:])

    init(
        listener: xpc_connection_t, peerRequirement: String?, idleTimeout: Duration,
        embeddings: TextEmbeddingService, classifier: ListenerClassifier, audio: LiveListenerAudio,
        activity: ListenerActivity
    ) {
        self.listener = listener
        self.peerRequirement = peerRequirement
        self.idleTimeout = idleTimeout
        self.embeddings = embeddings
        self.classifier = classifier
        self.audio = audio
        self.activity = activity
    }

    package static func live(
        serviceName: String = ModelListenerXPC.serviceName, idleTimeout: Duration = .seconds(900)
    ) throws -> ModelListenerXPCServer {
        guard let requirement = try ModelListenerXPC.localRequirement() else { throw ModelListenerXPC.signingRequired }
        let config = try SmithConfigLoader.load()
        let bucketTimeout = try D3DynamicBucketRuntime.idleTimeout(configuredIn: config)
        let bucketLimit = try D3DynamicBucketRuntime.maxIdleBuckets(configuredIn: config)
        let cache = ModelCacheManager()
        let lane = SerialExecutionLane()
        let flags = UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER)
        let listener = xpc_connection_create_mach_service(serviceName, nil, flags)
        return ModelListenerXPCServer(
            listener: listener, peerRequirement: requirement, idleTimeout: idleTimeout,
            embeddings: .embeddingGemma2Text(cache: cache, lane: lane),
            classifier: ListenerClassifier(lane: lane) {
                try await D3MiniClassifier.load(cache: cache, idleTimeout: bucketTimeout, maxIdleBuckets: bucketLimit)
            },
            audio: LiveListenerAudio(lane: lane), activity: ListenerActivity()
        )
    }

    func start() {
        xpc_connection_set_event_handler(listener) { [weak self] event in
            if xpc_get_type(event) == XPC_TYPE_CONNECTION { self?.accept(event) }
        }
        xpc_connection_activate(listener)
    }

    private func accept(_ connection: xpc_connection_t) {
        if let peerRequirement, xpc_connection_set_peer_code_signing_requirement(connection, peerRequirement) != 0 {
            xpc_connection_cancel(connection)
            return
        }
        let peer = ListenerPeer(connection)
        let key = ObjectIdentifier(connection)
        peers.withLock { $0[key] = peer }
        xpc_connection_set_event_handler(connection) { [weak self, weak peer] message in
            guard let self, let peer else { return }
            if xpc_get_type(message) == XPC_TYPE_ERROR {
                peer.close()
                _ = peers.withLock { $0.removeValue(forKey: key) }
            } else if xpc_get_type(message) == XPC_TYPE_DICTIONARY,
                      let reply = xpc_dictionary_create_reply(message),
                      activity.tryBegin() {
                let scheduled = peer.run { await self.respond(to: message, with: reply, on: connection) }
                if !scheduled { activity.end(countsAsWork: false) }
            }
        }
        xpc_connection_activate(connection)
        if activity.isStopping { peer.close() }
    }

    package func run() async throws {
        let signals = [SIGTERM, SIGINT].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number)
            source.setEventHandler { [weak self] in self?.activity.beginStopping() }
            source.resume()
            return source
        }
        defer {
            signals.forEach { $0.cancel() }
            stop()
        }
        start()
        let eviction = Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(30))
                await classifier.evictExpiredBuckets()
            }
        }
        defer { eviction.cancel() }
        while !activity.isStopping, let remaining = activity.timeUntilIdle(after: idleTimeout) {
            try await Task.sleep(for: min(remaining, .milliseconds(200)))
        }
        activity.beginStopping()
        let deadline = ContinuousClock.now + .seconds(30)
        while activity.inFlight > 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func stop() {
        activity.beginStopping()
        xpc_connection_cancel(listener)
        for peer in peers.withLock({ Array($0.values) }) { peer.close() }
    }

    private func respond(to message: xpc_object_t, with reply: xpc_object_t, on peer: xpc_connection_t) async {
        let operation = xpc_dictionary_get_string(message, ModelListenerXPC.opKey)
            .flatMap { ModelListenerOperation(rawValue: String(cString: $0)) }
        defer { activity.end(countsAsWork: operation != .health) }
        do {
            try Task.checkCancellation()
            guard let operation else { throw ModelListenerXPC.invalidMessage }
            let json = try ModelListenerXPC.data(xpc_dictionary_get_value(message, ModelListenerXPC.payloadKey),
                                                 limit: ModelListenerXPC.maxJSONBytes)
            let payload = try await dispatch(operation, json: json, message: message, reply: reply)
            ModelListenerXPC.setData(payload, key: ModelListenerXPC.payloadKey, in: reply)
        } catch {
            let failure = error as? SmithError ?? SmithError(code: "ml_listener_failed",
                                                             message: error.localizedDescription)
            let wire = ListenerWireError(code: failure.code, message: failure.message,
                                         exitCode: failure.exitCode.rawValue,
                                         remediation: failure.remediation, retrySafe: failure.retrySafe,
                                         retryAfterSeconds: failure.code == "model_compiling" ? 2 : nil)
            let envelope = ListenerReplyEnvelope<Bool>(commit: SmithCore.buildCommit, body: nil, error: wire)
            guard let data = try? JSONEncoder().encode(envelope) else { return }
            ModelListenerXPC.setData(data, key: ModelListenerXPC.payloadKey, in: reply)
        }
        if !Task.isCancelled {
            xpc_connection_send_message(peer, reply)
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                xpc_connection_send_barrier(peer) { continuation.resume() }
            }
        }
    }

    private func dispatch(
        _ operation: ModelListenerOperation, json: Data, message: xpc_object_t, reply: xpc_object_t
    ) async throws -> Data {
        let decoder = JSONDecoder()
        switch operation {
        case .health:
            return try await encode(health())
        case .embed:
            let input = try decoder.decode(ListenerEmbedRequest.self, from: json)
            guard !input.texts.isEmpty else { throw ModelListenerXPC.invalidMessage }
            let batch = try await embeddings.embed(texts: input.texts, offline: input.offline)
            activity.recordEmbeddings(modelID: batch.modelID)
            return try encode(batch)
        case .classify:
            let input = try decoder.decode(ListenerClassifyRequest.self, from: json)
            let images = try Self.images(in: message)
            return try await encode(classifier.batch(input, images: images))
        case .speak:
            let input = try decoder.decode(ListenerSpeakRequest.self, from: json)
            let (metadata, bytes) = try await audio.speech(input)
            ModelListenerXPC.setData(bytes, key: ModelListenerXPC.audioKey, in: reply)
            activity.recordAudio(modelID: metadata.model.rawValue)
            return try encode(metadata)
        case .transcribe:
            let input = try decoder.decode(ListenerTranscribeRequest.self, from: json)
            let bytes = try ModelListenerXPC.data(xpc_dictionary_get_value(message, ModelListenerXPC.audioKey),
                                                  limit: ModelListenerXPC.maxAudioBytes)
            let raw = try await audio.transcribe(input, bytes: bytes)
            activity.recordAudio(modelID: "parakeet-ultra")
            return try encode(raw)
        }
    }

    private func encode(_ body: some Codable & Sendable) throws -> Data {
        try JSONEncoder().encode(ListenerReplyEnvelope(commit: SmithCore.buildCommit, body: body, error: nil))
    }

    private static func images(in message: xpc_object_t) throws -> [Data] {
        guard let array = xpc_dictionary_get_value(message, ModelListenerXPC.imagesKey) else { return [] }
        guard xpc_get_type(array) == XPC_TYPE_ARRAY,
              xpc_array_get_count(array) <= ModelListenerXPC.maxClassifyBatchImages else {
            throw ModelListenerXPC.invalidMessage
        }
        var remaining = ModelListenerXPC.maxClassifyBatchBytes
        return try (0..<xpc_array_get_count(array)).map {
            let bytes = try ModelListenerXPC.data(xpc_array_get_value(array, $0), limit: remaining)
            remaining -= bytes.count
            return bytes
        }
    }

    private func health() async -> ListenerHealth {
        let snapshot = activity.snapshot()
        let modelID = snapshot.servedModelID ?? ModelManifest.embeddingGemma2TextModelID
        let loaded = await embeddings.isLoaded
        let loading = await embeddings.isLoading
        let embeddingModels = loaded ? [
            ListenerHealth.LoadedModel(
                id: modelID, computeUnits: "cpuAndNeuralEngine",
                idleSeconds: Self.wholeSeconds(snapshot.embeddingsIdle ?? snapshot.uptime)
            )
        ] : []
        let audioModels = await audio.loadedModelIDs().map {
            ListenerHealth.LoadedModel(
                id: $0, computeUnits: "cpuAndNeuralEngine",
                idleSeconds: Self.wholeSeconds(snapshot.audioIdle[$0] ?? snapshot.uptime)
            )
        }
        let buckets = await classifier.bucketIdleTimes.sorted { $0.key.rawValue < $1.key.rawValue }.map {
            ListenerHealth.LoadedModel(
                id: $0.key.rawValue, computeUnits: "cpuAndGPU", idleSeconds: Self.wholeSeconds($0.value)
            )
        }
        return ListenerHealth(
            status: "ok", version: SmithCore.version,
            commit: SmithCore.buildCommit,
            pid: getpid(),
            uptimeSeconds: Self.wholeSeconds(snapshot.uptime),
            residentBytes: Self.residentBytes(),
            idleSecondsRemaining: max(0, Self.wholeSeconds(idleTimeout - snapshot.idle)),
            traits: AudioRuntimeCapabilities.traits,
            compilingModels: loading ? [modelID] : [],
            loadedModels: embeddingModels + audioModels + buckets
        )
    }

    private static func wholeSeconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds)
    }

    private static func residentBytes() -> UInt64 {
        var usage = rusage_info_v2()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V2, $0)
            }
        }
        return status == 0 ? usage.ri_resident_size : 0
    }
}

/// Register before releasing the lock so disconnect cannot miss a task that has just been started.
private final class ListenerPeer: Sendable {
    private let connection: xpc_connection_t
    private let tasks = Mutex<[UUID: Task<Void, Never>]?>([:])

    init(_ connection: xpc_connection_t) { self.connection = connection }

    @discardableResult
    func run(_ work: @escaping @Sendable () async -> Void) -> Bool {
        tasks.withLock { tasks in
            guard tasks != nil else { return false }
            let id = UUID()
            tasks?[id] = Task {
                await work()
                _ = self.tasks.withLock { $0?.removeValue(forKey: id) }
            }
            return true
        }
    }

    func close() {
        let pending = tasks.withLock { tasks in
            defer { tasks = nil }
            return tasks
        }
        guard let pending else { return }
        for task in pending.values { task.cancel() }
        xpc_connection_cancel(connection)
    }
}

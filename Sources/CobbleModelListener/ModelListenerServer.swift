import CobbleAudioRuntime
import CobbleMLModels
import Foundation
import Hummingbird
import HummingbirdCore
import Logging
import NIOCore
import NIOHTTP1
import NIOPosix
import os
import SmithCore
import Synchronization

/// What the listener is doing right now: requests in flight and when it last did real work. The idle exit
/// and `/health` both read it.
final class ListenerActivity: Sendable {
    struct Snapshot {
        let uptime: Duration
        let idle: Duration
        let embeddingsIdle: Duration?
        let servedModelID: String?
        /// How long ago each audio model last served a request.
        let audioIdle: [String: Duration]
    }

    private struct State {
        var inFlight = 0
        var lastActivity: ContinuousClock.Instant
        var lastEmbeddings: ContinuousClock.Instant?
        var servedModelID: String?
        var lastAudioUse: [String: ContinuousClock.Instant] = [:]
    }

    private let startedAt = ContinuousClock.now
    private let state: Mutex<State>

    init() {
        state = Mutex(State(lastActivity: .now))
    }

    func begin() {
        state.withLock { $0.inFlight += 1 }
    }

    /// A status probe leaves the idle clock alone, so checking on the listener never keeps it alive.
    func end(countsAsWork: Bool) {
        state.withLock {
            $0.inFlight -= 1
            if countsAsWork { $0.lastActivity = .now }
        }
    }

    func recordEmbeddings(modelID: String) {
        state.withLock {
            $0.lastEmbeddings = .now
            $0.servedModelID = modelID
        }
    }

    func recordAudio(modelID: String) {
        state.withLock { $0.lastAudioUse[modelID] = .now }
    }

    var inFlight: Int {
        state.withLock { $0.inFlight }
    }

    /// How long to wait before the idle timeout could next be reached, or `nil` when it has been.
    func timeUntilIdle(after timeout: Duration) -> Duration? {
        state.withLock {
            // While a request is in flight, recheck shortly so idle exit never waits almost twice `timeout`.
            guard $0.inFlight == 0 else { return min(timeout, .seconds(5)) }
            let remaining = timeout - (ContinuousClock.now - $0.lastActivity)
            return remaining > .zero ? remaining : nil
        }
    }

    func snapshot() -> Snapshot {
        let now = ContinuousClock.now
        return state.withLock {
            Snapshot(
                uptime: now - startedAt,
                idle: now - $0.lastActivity,
                embeddingsIdle: $0.lastEmbeddings.map { now - $0 },
                servedModelID: $0.servedModelID,
                audioIdle: $0.lastAudioUse.mapValues { now - $0 }
            )
        }
    }
}

/// The open client connections, so a stopping listener can close keep-alive connections that would
/// otherwise hold it open.
private final class ListenerConnections: Sendable {
    private let channels = Mutex<[ObjectIdentifier: any Channel]>([:])

    func track(_ channel: any Channel) {
        let key = ObjectIdentifier(channel)
        channels.withLock { $0[key] = channel }
        channel.closeFuture.whenComplete { _ in
            _ = self.channels.withLock { $0.removeValue(forKey: key) }
        }
    }

    func closeAll() {
        for channel in channels.withLock({ Array($0.values) }) {
            channel.close(promise: nil)
        }
    }
}

public struct ListenerSpeechInput: Sendable, Equatable {
    public let input: String
    public let model: String?
    public let voice: String?
    public let responseFormat: String?
    public let kokoroFolded: Bool

    public init(
        input: String,
        model: String? = nil,
        voice: String? = nil,
        responseFormat: String? = nil,
        kokoroFolded: Bool = false
    ) {
        self.input = input
        self.model = model
        self.voice = voice
        self.responseFormat = responseFormat
        self.kokoroFolded = kokoroFolded
    }
}

public struct ListenerTranscribeInput: Sendable, Equatable {
    public let audioBytes: Data
    public let filename: String
    public let model: String?
    public let language: String?
    public let responseFormat: String?

    public init(
        audioBytes: Data,
        filename: String,
        model: String? = nil,
        language: String? = nil,
        responseFormat: String? = nil
    ) {
        self.audioBytes = audioBytes
        self.filename = filename
        self.model = model
        self.language = language
        self.responseFormat = responseFormat
    }
}

/// The loopback Model Listener serves classification, embeddings, and audio. It loads each model on demand
/// and stops when idle.
public final class ModelListenerServer: Sendable {
    private typealias Connection = HTTP1Channel.Value
    private typealias Bind = @Sendable (
        ServerBootstrap, @escaping @Sendable (any Channel) -> EventLoopFuture<Connection>
    ) async throws -> NIOAsyncChannel<Connection, Never>

    private static let log = os.Logger(subsystem: CobbleMLModels.logSubsystem, category: "listener")
    private static let signposter = OSSignposter(subsystem: CobbleMLModels.logSubsystem, category: "listener")
    /// How long a stopping listener lets requests already in flight finish.
    private static let drainLimit = Duration.seconds(30)

    public typealias SpeechHandler = @Sendable (ListenerSpeechInput) async throws -> EncodedAudioPayload
    public typealias TranscribeHandler = @Sendable (ListenerTranscribeInput) async throws -> Data

    public let configuration: ModelListenerConfiguration
    private let classifier: ListenerClassifier
    private let evictionInterval: Duration
    private let embeddings: TextEmbeddingService
    private let isCompilingEmbeddings: @Sendable () async -> Bool
    private let cachedModelIDs: @Sendable () -> [String]
    private let speechHandler: SpeechHandler
    private let transcribeHandler: TranscribeHandler
    private let loadedAudioModelIDs: @Sendable () async -> [String]

    /// A handler left `nil` is served by this process's own models: speech through the `MLAudioTTS` build's
    /// synthesis service, transcription through warm Parakeet Ultra. Neither loads until a request needs it.
    public init(
        embeddings: TextEmbeddingService,
        configuration: ModelListenerConfiguration = .init(),
        isCompilingEmbeddings: @escaping @Sendable () async -> Bool = { false },
        cachedModelIDs: @escaping @Sendable () -> [String] = { [] },
        speechHandler: SpeechHandler? = nil,
        transcribeHandler: TranscribeHandler? = nil,
        evictionInterval: Duration = .seconds(30),
        loadClassifier: @escaping @Sendable () async throws -> any WarmD3Classifying = {
            try await D3MiniClassifier.load(maxIdleBuckets: 1)
        }
    ) {
        self.classifier = ListenerClassifier(lane: embeddings.lane, load: loadClassifier)
        precondition(evictionInterval > .zero)
        self.evictionInterval = evictionInterval
        self.configuration = configuration
        self.embeddings = embeddings
        self.isCompilingEmbeddings = isCompilingEmbeddings
        self.cachedModelIDs = cachedModelIDs
        let live = LiveListenerAudio(lane: embeddings.lane)
        self.speechHandler = speechHandler ?? { try await live.speech($0) }
        self.transcribeHandler = transcribeHandler ?? { try await live.transcribe($0) }
        loadedAudioModelIDs = { await live.loadedModelIDs() }
    }

    /// Binds `127.0.0.1:<port>` and serves it; `0` picks a free port, reported on the handle. There is no
    /// way to bind any other interface.
    public func start(port: Int) async throws -> ModelListenerHandle {
        guard (0...65_535).contains(port) else {
            throw SmithError(
                code: "invalid_port", message: "Port \(port) is outside 0-65535.", exitCode: .usageError
            )
        }
        return try await serve { bootstrap, initializer in
            try await bootstrap.bind(host: "127.0.0.1", port: port, childChannelInitializer: initializer)
        }
    }

    /// Serves a socket that is already bound and listening on loopback, such as the one launchd hands over.
    /// The listener owns the descriptor from here and closes it when it stops.
    public func start(boundSocketFD: Int32) async throws -> ModelListenerHandle {
        try LaunchdSocket.requireLoopback(boundSocketFD)
        return try await serve { bootstrap, initializer in
            try await bootstrap.bind(boundSocketFD, childChannelInitializer: initializer)
        }
    }

    private func serve(_ bind: Bind) async throws -> ModelListenerHandle {
        let activity = ListenerActivity()
        let connections = ListenerConnections()
        let http = makeHTTPChannel(activity: activity)
        let quiet = Logging.Logger(label: "\(CobbleMLModels.logSubsystem).listener") { _ in SwiftLogNoOpLogHandler() }
        let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)

        let server: NIOAsyncChannel<Connection, Never>
        do {
            server = try await bind(bootstrap) { channel in
                connections.track(channel)
                return http.setup(channel: channel, logger: quiet)
            }
        } catch {
            throw SmithError(
                code: "listener_bind_failed",
                message: "The Model Listener could not start serving its socket: \(error)",
                exitCode: .runtimeOrUncertainFailure
            )
        }
        let port = server.channel.localAddress?.port ?? 0
        Self.log.info("Listening on 127.0.0.1:\(port, privacy: .public)")

        let serving = Task {
            async let _: Void = evictBucketsWhileServing()
            await withDiscardingTaskGroup { group in
                try? await server.executeThenClose { inbound in
                    for try await connection in inbound {
                        group.addTask { await http.handle(value: connection, logger: quiet) }
                    }
                }
                await Self.drain(activity, then: connections)
            }
            Self.log.info("Stopped")
        }
        let idleExit = Task { [idleTimeout = configuration.idleTimeout] in
            while let wait = activity.timeUntilIdle(after: idleTimeout) {
                do { try await Task.sleep(for: wait) } catch { return }
            }
            Self.log.info("Idle timeout reached, stopping")
            try? await server.channel.close()
        }
        return ModelListenerHandle(
            port: port,
            onWait: { await serving.value },
            onShutdown: {
                idleExit.cancel()
                try? await server.channel.close()
                await serving.value
            }
        )
    }

    private func evictBucketsWhileServing() async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: evictionInterval) } catch { return }
            await classifier.evictExpiredBuckets()
        }
    }

    /// Once no new connection can arrive: lets requests in flight finish, then closes what is left open.
    private static func drain(_ activity: ListenerActivity, then connections: ListenerConnections) async {
        let deadline = ContinuousClock.now + drainLimit
        while activity.inFlight > 0, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        connections.closeAll()
    }

    /// Wraps the router in HummingbirdCore's HTTP/1.1 connection handling, counting each request as in
    /// flight from its first byte to its last so the idle exit never cuts one off.
    private func makeHTTPChannel(activity: ListenerActivity) -> HTTP1Channel {
        let router = Router()
        ListenerRoutes(
            embeddings: embeddings, configuration: configuration, isCompilingEmbeddings: isCompilingEmbeddings,
            cachedModelIDs: cachedModelIDs, loadedAudioModelIDs: loadedAudioModelIDs, classifier: classifier,
            activity: activity
        ).register(on: router)
        ClassifyRoutes(classifier: classifier).register(on: router)
        AudioRoutes(speech: speechHandler, transcribe: transcribeHandler, activity: activity).register(on: router)
        let responder = router.buildResponder()
        let quiet = Logging.Logger(label: "\(CobbleMLModels.logSubsystem).request") { _ in SwiftLogNoOpLogHandler() }

        return HTTP1Channel { (request, writer: consuming ResponseWriter, channel) in
            let path = request.uri.path
            let method = request.method.rawValue
            activity.begin()
            let interval = Self.signposter.beginInterval(
                "request", id: Self.signposter.makeSignpostID(), "\(method, privacy: .public) \(path, privacy: .public)"
            )
            defer {
                Self.signposter.endInterval("request", interval)
                activity.end(countsAsWork: path != "/health")
            }
            var response: Response
            do {
                let context = BasicRequestContext(source: .init(channel: channel, logger: quiet))
                response = try await responder.respond(to: request, context: context)
            } catch let error as HTTPParserError {
                // HummingbirdCore answers a malformed request itself and closes the connection.
                throw error
            } catch {
                Self.log.error("Request failed: \(String(describing: error), privacy: .public)")
                response = ListenerFailure(
                    status: .internalServerError, code: "internal_error", message: "The request could not be served."
                ).response
            }
            Self.log.debug(
                "\(method, privacy: .public) \(path, privacy: .public) -> \(response.status.code, privacy: .public)"
            )
            let bodyWriter = try await writer.writeHead(response.head)
            try await response.body.write(bodyWriter)
        }
    }
}

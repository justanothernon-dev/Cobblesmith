import CobbleMLModels
import CobbleModelListener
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

struct ListenerReplyForTest {
    let status: Int
    let headers: [String: String]
    let body: Data

    func json() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }
}

enum ListenerHTTP {
    static func send(
        port: Int, path: String, body: String? = nil, headers: [String: String] = [:]
    ) async throws -> ListenerReplyForTest {
        var request = URLRequest(url: try #require(URL(string: "http://127.0.0.1:\(port)\(path)")))
        if let body {
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        let http = try #require(response as? HTTPURLResponse)
        var fields: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            fields["\(name)".lowercased()] = "\(value)"
        }
        return ListenerReplyForTest(status: http.statusCode, headers: fields, body: data)
    }

    /// Starts a listener over a stub model on a free loopback port.
    static func startListener(
        received: SharedBox<[String]> = .init([]),
        windowed: Bool = false,
        configuration: ModelListenerConfiguration = .init(idleTimeout: .seconds(60)),
        isCompiling: @escaping @Sendable () async -> Bool = { false },
        cachedModelIDs: @escaping @Sendable () -> [String] = { [] }
    ) async throws -> ModelListenerHandle {
        let service = TextEmbeddingService { StubEmbeddingBackend(received: received, windowed: windowed) }
        return try await ModelListenerServer(
            embeddings: service, configuration: configuration, isCompilingEmbeddings: isCompiling,
            cachedModelIDs: cachedModelIDs
        ).start(port: 0)
    }
}

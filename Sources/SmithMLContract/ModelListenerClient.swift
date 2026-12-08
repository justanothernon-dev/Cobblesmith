import Foundation
import SmithCore

/// A `URLSession` client for the Model Listener's loopback HTTP API, so `cobble` reaches warm models
/// without linking any server or model code.
public struct ModelListenerClient: Sendable {
    /// The listener could not be reached at all, as opposed to answering with an error.
    public struct Unreachable: Error, Sendable {}

    public let baseURL: URL
    private let session: URLSession

    public init(baseURL: URL = ModelListenerEndpoint.defaultBaseURL) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.init(baseURL: baseURL, session: URLSession(configuration: configuration))
    }

    init(baseURL: URL, session: URLSession) {
        self.baseURL = baseURL
        self.session = session
    }

    /// The listener's `/health` reply, or `nil` when it does not answer in time. Connecting wakes a dormant
    /// listener, so passive callers check that one is running first.
    package func healthJSON(timeout: TimeInterval = 2) async -> JSONValue? {
        guard let reply = try? await send(path: "health", timeout: timeout), reply.status == 200 else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: reply.body)
    }

    /// The build commit the listener reports.
    public func commit(timeout: TimeInterval = 30) async throws -> String {
        let reply = try await send(path: "health", timeout: timeout)
        guard reply.status == 200,
              let health = try? JSONDecoder().decode(ListenerHealthReply.self, from: reply.body) else {
            throw Self.failure(reply, fallback: "The Model Listener did not report its health.")
        }
        return health.commit
    }

    /// The client for a listener that answers and was built from `expectedCommit`. `nil` means there is no
    /// listener to use: none is installed, or its job file was never loaded, or it is gone. A listener from
    /// another commit is refused.
    public static func verified(baseURL: URL?, expectedCommit: String) async throws -> ModelListenerClient? {
        guard let baseURL else { return nil }
        let client = ModelListenerClient(baseURL: baseURL)
        let commit: String
        do {
            commit = try await client.commit()
        } catch is Unreachable {
            return nil
        }
        guard commit == expectedCommit else {
            throw SmithError(
                code: "ml_version_mismatch",
                message: "The Model Listener was built from commit \(commit), "
                    + "but cobble was built from \(expectedCommit).",
                exitCode: .usageError,
                remediation: "Rebuild both from one checkout with scripts/install-macos.sh."
            )
        }
        return client
    }

    /// Whether `modelID` is compiled on disk, so embedding it needs no download.
    public func isCached(modelID: String) async throws -> Bool {
        let reply = try await send(path: "v1/models", timeout: 30)
        guard reply.status == 200,
              let list = try? JSONDecoder().decode(ListenerModelsReply.self, from: reply.body) else {
            throw Self.failure(reply, fallback: "The Model Listener did not list its models.")
        }
        return list.data.contains { $0.id == modelID && $0.cached == true }
    }

    /// Embeds `texts` exactly as given. While the model compiles the listener answers `503`; this waits the
    /// `Retry-After` it names and tries again until `patience` runs out.
    public func embed(
        texts: [String],
        patience: Duration = .seconds(900),
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws -> EmbeddedTextBatch {
        let body = try JSONEncoder().encode(["input": texts])
        var waited = Duration.zero
        while true {
            let reply = try await send(path: "v1/embeddings", body: body, timeout: 600)
            if reply.status == 503, waited < patience {
                let pause = Duration.seconds(min(max(reply.retryAfterSeconds ?? 5, 1), 60))
                try await sleep(pause)
                waited += pause
                continue
            }
            guard reply.status == 200,
                  let decoded = try? JSONDecoder().decode(ListenerEmbeddingsReply.self, from: reply.body) else {
                throw Self.failure(reply, fallback: "The Model Listener returned no embeddings.")
            }
            return EmbeddedTextBatch(
                modelID: decoded.model,
                vectors: decoded.data.sorted { $0.index < $1.index }.map(\.embedding),
                promptTokens: decoded.usage["prompt_tokens"] ?? 0,
                windowed: reply.windowed
            )
        }
    }

    struct Reply {
        let status: Int
        let body: Data
        let retryAfterSeconds: Int?
        let windowed: Bool
    }

    func send(
        path: String, body: Data? = nil, contentType: String = "application/json", timeout: TimeInterval
    ) async throws -> Reply {
        var request = URLRequest(url: baseURL.appendingPathComponent(path), timeoutInterval: timeout)
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw Unreachable() }
            return Reply(
                status: http.statusCode,
                body: data,
                retryAfterSeconds: http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init),
                windowed: http.value(forHTTPHeaderField: "X-Embedding-Windowed") == "true"
            )
        } catch is URLError {
            throw Unreachable()
        }
    }

    /// The listener's own error code and message when it sent one.
    static func failure(_ reply: Reply, fallback: String) -> SmithError {
        let detail = (try? JSONDecoder().decode(ListenerErrorReply.self, from: reply.body))?.error
        return SmithError(
            code: detail?.code ?? "ml_listener_failed",
            message: detail?.message ?? "\(fallback) (HTTP \(reply.status))",
            exitCode: [400, 413, 501].contains(reply.status) ? .usageError : .runtimeOrUncertainFailure,
            retrySafe: reply.status == 503
        )
    }
}

private struct ListenerHealthReply: Decodable {
    let commit: String
}

private struct ListenerModelsReply: Decodable {
    let data: [ListenerModelEntry]
}

private struct ListenerModelEntry: Decodable {
    let id: String
    let cached: Bool?
}

private struct ListenerEmbeddingsReply: Decodable {
    let model: String
    let data: [ListenerEmbeddingItem]
    let usage: [String: Int]
}

private struct ListenerEmbeddingItem: Decodable {
    let index: Int
    let embedding: [Float]
}

private struct ListenerErrorReply: Decodable {
    let error: ListenerErrorDetail
}

private struct ListenerErrorDetail: Decodable {
    let code: String?
    let message: String?
}

/// How `cobble` gets embeddings: from the Model Listener when one is installed, so a burst of commands
/// shares one loaded model, and otherwise from a one-shot `cobble-ml embed`.
public struct EmbeddingsTransport: Sendable {
    public typealias Subprocess = @Sendable (_ texts: [String], _ offline: Bool) async throws -> EmbeddedTextBatch

    private let listenerBaseURL: URL?
    private let expectedCommit: String
    private let embeddingModelID: String?
    private let subprocess: Subprocess

    /// `embeddingModelID` is the model an `offline` request must find already cached on the listener.
    public init(
        listenerBaseURL: URL?,
        expectedCommit: String = SmithCore.buildCommit,
        embeddingModelID: String? = nil,
        subprocess: @escaping Subprocess
    ) {
        self.listenerBaseURL = listenerBaseURL
        self.expectedCommit = expectedCommit
        self.embeddingModelID = embeddingModelID
        self.subprocess = subprocess
    }

    public func embed(texts: [String], offline: Bool = false) async throws -> EmbeddedTextBatch {
        // Without a listener to use, the one-shot path still works.
        guard let client = try await ModelListenerClient.verified(
            baseURL: listenerBaseURL, expectedCommit: expectedCommit
        ) else {
            return try await subprocess(texts, offline)
        }
        // The listener downloads a missing model on demand, which an offline request must never cause.
        if offline, try await !client.isCached(modelID: embeddingModelID ?? "") {
            return try await subprocess(texts, offline)
        }
        return try await client.embed(texts: texts)
    }
}

public extension ModelListenerClient {
    /// Sends a flat request so an invalid single item retains its normal fatal CLI error.
    func classify(_ item: ClassifyBatchItem, relativeTo cwd: String, offline: Bool = false) async throws
        -> ClassifyResult {
        let body = try ListenerClassifyInput.encode(item, id: nil, relativeTo: cwd, offline: offline)
        guard body.count <= ListenerClassifyInput.maxRequestBytes else { throw ListenerClassifyInput.tooLarge }
        return try await classifyReply(body, count: 1, as: ClassifyResult.self)[0]
    }

    /// Reads images one at a time and sends bounded requests. Locally unreadable items keep their places
    /// alongside the results from the listener.
    func classify(_ lines: [ClassifyBatchLine], relativeTo cwd: String, offline: Bool = false) async throws
        -> [ClassifyBatchResultItem] {
        var results = [ClassifyBatchResultItem?](repeating: nil, count: lines.count)
        var chunk = ListenerClassifyChunk(offline: offline)

        func flush(_ chunk: ListenerClassifyChunk) async throws {
            guard !chunk.indices.isEmpty else { return }
            let reply = try await classifyReply(
                chunk.payload, count: chunk.indices.count, as: ClassifyBatchResultItem.self
            )
            for (index, answer) in zip(chunk.indices, reply) { results[index] = answer }
        }

        for (index, line) in lines.enumerated() {
            let bytes: Data
            let hasImage: Bool
            do {
                let item = try line.item.get()
                hasImage = item.imagePath != nil
                bytes = try ListenerClassifyInput.encode(item, id: line.id, relativeTo: cwd)
            } catch {
                results[index] = ClassifyBatchResultItem(id: line.id, error: error)
                continue
            }
            if !chunk.fits(bytes: bytes.count, image: hasImage) {
                try await flush(chunk)
                chunk = ListenerClassifyChunk(offline: offline)
            }
            guard chunk.fits(bytes: bytes.count, image: hasImage) else {
                results[index] = ClassifyBatchResultItem(id: line.id, error: ListenerClassifyInput.tooLarge)
                continue
            }
            chunk.append(bytes, at: index, image: hasImage)
        }
        try await flush(chunk)
        return results.compactMap { $0 }
    }

    private func classifyReply<Item: Decodable>(
        _ payload: Data, count: Int, as _: Item.Type
    ) async throws -> [Item] {
        let reply = try await send(path: "v1/classify", body: payload, timeout: 3_600)
        guard reply.status == 200,
              let page = try? JSONDecoder().decode(ListenerClassifyPage<Item>.self, from: reply.body),
              page.results.count == count else {
            throw Self.failure(reply, fallback: "The Model Listener returned an incomplete classification reply.")
        }
        return page.results
    }
}

private struct ListenerClassifyPage<Item: Decodable>: Decodable {
    let results: [Item]
}

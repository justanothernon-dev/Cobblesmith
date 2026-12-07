import Foundation
import SmithCore

/// The JSON `POST /v1/audio/transcriptions` returns. `verbose_json` adds the duration and timings.
public struct ListenerTranscriptionReply: Codable, Sendable, Equatable {
    public let text: String
    public let language: String?
    public let durationSeconds: Double?
    public let segments: [TranscriptSegment]?
    public let words: [TranscriptWord]?

    public init(
        text: String,
        language: String? = nil,
        durationSeconds: Double? = nil,
        segments: [TranscriptSegment]? = nil,
        words: [TranscriptWord]? = nil
    ) {
        self.text = text
        self.language = language
        self.durationSeconds = durationSeconds
        self.segments = segments
        self.words = words
    }
}

public extension ModelListenerClient {
    /// Synthesizes `request.text` on the listener and returns the encoded audio bytes.
    func speech(_ request: SpeakRequest) async throws -> Data {
        var body: [String: JSONValue] = [
            "input": .string(request.text),
            "model": .string(request.model.rawValue),
            "response_format": .string(request.format.rawValue)
        ]
        if let voice = request.voice { body["voice"] = .string(voice) }
        if request.kokoroFolded { body["kokoro_folded"] = .bool(true) }
        let reply = try await send(path: "v1/audio/speech", body: try JSONEncoder().encode(body), timeout: 3_600)
        guard reply.status == 200, !reply.body.isEmpty else {
            throw Self.failure(reply, fallback: "The Model Listener returned no audio.")
        }
        return reply.body
    }

    /// Uploads one media file's bytes and returns its transcript with segment and word timings.
    func transcribe(fileAt url: URL, language: String? = nil) async throws -> ListenerTranscriptionReply {
        guard let audio = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw SmithError(
                code: "file_not_found", message: "Media file not found at \(url.path).", exitCode: .notFound
            )
        }
        let boundary = "cobble-\(UUID().uuidString)"
        var fields = ["model": ModelListenerEndpoint.transcriptionModelID, "response_format": "verbose_json"]
        if let language { fields["language"] = language }
        var body = Data()
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        // Only the extension travels, so the listener can tell the container; it never learns the path.
        let filename = "audio." + (url.pathExtension.isEmpty ? "wav" : url.pathExtension.lowercased())
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".utf8))
        body.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(audio)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        // A long recording sends nothing back until it is done, so the wait matches the one-shot path.
        let reply = try await send(
            path: "v1/audio/transcriptions", body: body,
            contentType: "multipart/form-data; boundary=\(boundary)", timeout: 12 * 60 * 60
        )
        guard reply.status == 200,
              let decoded = try? JSONDecoder().decode(ListenerTranscriptionReply.self, from: reply.body) else {
            throw Self.failure(reply, fallback: "The Model Listener returned no transcript.")
        }
        return decoded
    }
}

/// How `cobble speak` gets audio: from the Model Listener's warm model when one is installed, and otherwise
/// from a one-shot `cobble-ml speak`, which writes the file and prints the receipt itself.
public struct SpeechTransport: Sendable {
    public typealias Subprocess = @Sendable () async throws -> PermissionHostOneShotResult

    private let listenerBaseURL: URL?
    private let expectedCommit: String
    private let subprocess: Subprocess

    public init(
        listenerBaseURL: URL?,
        expectedCommit: String = SmithCore.buildCommit,
        subprocess: @escaping Subprocess
    ) {
        self.listenerBaseURL = listenerBaseURL
        self.expectedCommit = expectedCommit
        self.subprocess = subprocess
    }

    public func speak(_ request: SpeakRequest) async throws -> PermissionHostOneShotResult {
        try SpeakOutput.checkDestination(request.outputURL)
        // The listener downloads a missing model on demand, which an offline request must never cause.
        guard !request.offline, let client = try await ModelListenerClient.verified(
            baseURL: listenerBaseURL, expectedCommit: expectedCommit
        ) else {
            return try await subprocess()
        }
        let audio: Data
        do {
            audio = try await client.speech(request)
        } catch is ModelListenerClient.Unreachable {
            return try await subprocess()
        } catch let error as SmithError where error.code == "capability_not_built" {
            // The one-shot path reports the missing trait with the command that fixes it.
            return try await subprocess()
        }
        let receipt = try SpeakOutput.write(audio, for: request)
        return try SmithRenderer.renderList(SmithPage(results: [receipt]))
    }
}

/// How a plain `cobble transcribe --engine fluid` runs: on the Model Listener's warm Parakeet Ultra when one
/// is installed, shaped by the same result, export, and spill flow, and otherwise in a one-shot
/// `cobble-ml transcribe`. Diarization, offline runs, and uploads over the listener's cap stay one-shot.
public struct TranscriptionTransport: Sendable {
    public typealias Subprocess = @Sendable () async throws -> PermissionHostOneShotResult

    public enum Input: Sendable {
        case files([URL])
        /// One audio file already resolved from a recording, such as a staged Voice Memo.
        case resolved(URL, source: TranscriptionSourceLabel, protectedRoots: [URL])

        var urls: [URL] {
            switch self {
            case .files(let urls): urls
            case .resolved(let url, _, _): [url]
            }
        }
    }

    /// Room for the multipart framing around the file inside the listener's body cap.
    static let maxFileBytes = ModelListenerEndpoint.maxAudioUploadBytes - 64 * 1024

    private let listenerBaseURL: URL?
    private let expectedCommit: String
    private let subprocess: Subprocess

    public init(
        listenerBaseURL: URL?,
        expectedCommit: String = SmithCore.buildCommit,
        subprocess: @escaping Subprocess
    ) {
        self.listenerBaseURL = listenerBaseURL
        self.expectedCommit = expectedCommit
        self.subprocess = subprocess
    }

    public func transcribe(
        _ input: Input, options: TranscriptionOptions
    ) async throws -> PermissionHostOneShotResult {
        guard !options.diarize, !options.offline, Self.fitsListener(input.urls),
              let client = try await ModelListenerClient.verified(
                baseURL: listenerBaseURL, expectedCommit: expectedCommit
              ) else {
            return try await subprocess()
        }
        let service = TranscriptionService(engine: ListenerTranscriptionEngine(client: client))
        switch input {
        case .files(let urls):
            let batch = try await service.transcribeBatch(urls: urls, options: options)
            return try SmithRenderer.renderList(
                SmithPage(results: batch.items, hasBatchPartialFailure: batch.partialFailure)
            )
        case .resolved(let url, let source, let protectedRoots):
            let item = try await service.transcribeResolvedAudio(
                at: url, source: source, options: options, protectedRoots: protectedRoots
            )
            return try SmithRenderer.renderList(SmithPage(results: [item]))
        }
    }

    /// Whether every input is a readable file small enough to upload. Anything else goes to the one-shot
    /// path, which reports a missing or unreadable file the usual way.
    private static func fitsListener(_ urls: [URL]) -> Bool {
        urls.allSatisfy { url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            return size.map { $0 <= maxFileBytes } ?? false
        }
    }
}

/// Transcribes by uploading the file's bytes to the Model Listener, which decodes them and runs its warm model.
struct ListenerTranscriptionEngine: FileTranscriptionEngine {
    let client: ModelListenerClient

    func prepare(configuration: EngineConfiguration) async throws {}

    func transcribe(
        stagedPCMURL: URL, duration: Double, configuration: EngineConfiguration
    ) async throws -> RawTranscriptionOutput {
        try await transcribe(fileAt: stagedPCMURL, configuration: configuration)
    }

    func transcribe(fileAt url: URL, configuration: EngineConfiguration) async throws -> RawTranscriptionOutput {
        let reply: ListenerTranscriptionReply
        do {
            reply = try await client.transcribe(fileAt: url)
        } catch is ModelListenerClient.Unreachable {
            throw SmithError(
                code: "ml_listener_unreachable",
                message: "The Model Listener stopped answering while transcribing \(url.path).",
                exitCode: .runtimeOrUncertainFailure,
                retrySafe: true
            )
        }
        return RawTranscriptionOutput(
            text: reply.text, duration: reply.durationSeconds ?? 0,
            words: reply.words ?? [], segments: reply.segments ?? []
        )
    }
}

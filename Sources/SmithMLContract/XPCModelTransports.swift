import Darwin
import Foundation
import SmithCore

package struct SpeechTransport: Sendable {
    let client: ModelListenerXPCClient?
    let subprocess: @Sendable () async throws -> PermissionHostOneShotResult

    package init(client: ModelListenerXPCClient?,
                 subprocess: @escaping @Sendable () async throws -> PermissionHostOneShotResult) {
        self.client = client
        self.subprocess = subprocess
    }

    package func speak(_ request: SpeakRequest) async throws -> PermissionHostOneShotResult {
        try SpeakOutput.checkDestination(request.outputURL)
        if let client {
            let input = ListenerSpeakRequest(text: request.text, model: request.model, voice: request.voice,
                                             temperature: request.temperature, format: request.format,
                                             offline: request.offline)
            do {
                let (reply, audio) = try await client.request(.speak, input, as: ListenerSpeakReply.self)
                guard reply.format == input.format, reply.model == input.model, let audio, !audio.isEmpty else {
                    throw ModelListenerXPC.invalidMessage
                }
                let receipt = try SpeakOutput.write(audio, for: request, voice: reply.voice,
                                                    durationSeconds: reply.durationSeconds)
                return try SmithRenderer.renderList(SmithPage(results: [receipt]))
            } catch is ModelListenerXPCClient.Fallback {}
        }
        return try await subprocess()
    }
}

package struct TranscriptionTransport: Sendable {
    package typealias Subprocess = @Sendable () async throws -> PermissionHostOneShotResult
    package typealias RawFallback = @Sendable (URL, Bool) async throws -> RawTranscriptionOutput
    package enum Input: Sendable {
        case files([URL])
        case resolved(URL, source: TranscriptionSourceLabel, protectedRoots: [URL])

        var urls: [URL] {
            switch self {
            case .files(let urls): urls
            case .resolved(let url, _, _): [url]
            }
        }
    }

    let listener: @Sendable () throws -> ModelListenerXPCClient?
    let subprocess: Subprocess
    let rawFallback: RawFallback

    package init(listener: @escaping @Sendable () throws -> ModelListenerXPCClient?,
                 rawFallback: @escaping RawFallback, subprocess: @escaping Subprocess) {
        self.listener = listener
        self.rawFallback = rawFallback
        self.subprocess = subprocess
    }

    package func transcribe(
        _ input: Input, options: TranscriptionOptions
    ) async throws -> PermissionHostOneShotResult {
        guard !options.diarize, input.urls.allSatisfy(Self.fitsListener), let client = try listener() else {
            return try await subprocess()
        }
        let engine = ListenerTranscriptionEngine(client: client, fallback: input.urls.count > 1 ? rawFallback : nil)
        let service = TranscriptionService(engine: engine)
        do {
            switch input {
            case .files(let urls):
                if urls.count > 1 {
                    // A batch records individual engine failures inline. Check availability before entering it.
                    _ = try await client.healthJSON()
                }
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
        } catch is ModelListenerXPCClient.Fallback {
            return try await subprocess()
        }
    }

    private static func fitsListener(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize else { return false }
        return size <= ModelListenerXPC.maxAudioBytes
    }
}

private struct ListenerTranscriptionEngine: FileTranscriptionEngine {
    let client: ModelListenerXPCClient

    let fallback: TranscriptionTransport.RawFallback?

    func prepare(configuration: EngineConfiguration) async throws {}

    func transcribe(
        stagedPCMURL: URL, duration: Double, configuration: EngineConfiguration
    ) async throws -> RawTranscriptionOutput {
        try await transcribe(fileAt: stagedPCMURL, configuration: configuration)
    }

    func transcribe(fileAt url: URL, configuration: EngineConfiguration) async throws -> RawTranscriptionOutput {
        do {
            return try await upload(url, offline: configuration.offline)
        } catch is ModelListenerXPCClient.Fallback {
            guard let fallback else { throw ModelListenerXPCClient.Fallback() }
            return try await fallback(url, configuration.offline)
        }
    }

    private func upload(_ url: URL, offline: Bool) async throws -> RawTranscriptionOutput {
        try SmithPathSafety.validateDestinationURL(url, context: .init(policy: ModelListenerXPCClient.inputPathPolicy))
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw ModelListenerXPCClient.Fallback() }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        try ModelListenerXPCClient.validateOpenDescriptor(descriptor, fallbackURL: url)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= ModelListenerXPC.maxAudioBytes else { throw ModelListenerXPCClient.Fallback() }
        let audio = try handle.read(upToCount: ModelListenerXPC.maxAudioBytes + 1) ?? Data()
        guard audio.count <= ModelListenerXPC.maxAudioBytes else { throw ModelListenerXPCClient.Fallback() }
        let input = ListenerTranscribeRequest(filenameHint: "audio." + url.pathExtension,
                                              offline: offline)
        return try await client.request(.transcribe, input, audio: audio, as: RawTranscriptionOutput.self).0
    }
}

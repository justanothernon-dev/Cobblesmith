import Foundation
import GrannyCore

/// Coordinates decoding, engine execution, and compact JSON result shaping for local audio files.
public struct TranscriptionService: Sendable {
    public let engine: any TranscriptionEngine
    public let temporaryRoot: URL

    public init(
        engine: any TranscriptionEngine,
        temporaryRoot: URL = FileManager.default.temporaryDirectory
    ) {
        self.engine = engine
        self.temporaryRoot = temporaryRoot
    }

    public func transcribeFile(
        at url: URL,
        options: TranscriptionOptions = .init()
    ) async throws -> TranscriptionResultItem {
        let configuration = EngineConfiguration(offline: options.offline, diarize: options.diarize)
        return try await MediaAudioDecoder.withStagedPCM(from: url, temporaryRoot: temporaryRoot) { staged in
            try await engine.prepare(configuration: configuration)
            try Task.checkCancellation()
            let output = try await engine.transcribe(
                stagedPCMURL: staged.url,
                duration: staged.duration,
                configuration: configuration
            )
            return TranscriptionResultItem(
                file: url.path,
                text: output.text,
                duration: output.duration,
                characters: output.text.count,
                segments: output.segments,
                words: options.includeWords ? output.words : nil
            )
        }
    }

    /// Transcribes inputs in order, preparing the engine at most once. With several inputs, per-file failures
    /// are recorded inline and flagged as a partial failure; a single input's failure, a model-load failure,
    /// or invalid export flags are thrown.
    public func transcribeBatch(
        urls: [URL],
        options: TranscriptionOptions = .init()
    ) async throws -> TranscriptionBatchResult {
        let plan = try TranscriptExporter.plan(inputs: urls, options: options)
        let configuration = EngineConfiguration(offline: options.offline, diarize: options.diarize)
        let preparation = EnginePreparation(engine: engine, configuration: configuration)
        var items: [TranscriptionResultItem] = []
        var partialFailure = false
        for (index, url) in urls.enumerated() {
            do {
                items.append(try await batchItem(
                    url: url, options: options, targets: plan?[index], preparation: preparation
                ))
            } catch let failure as EnginePreparationFailure {
                throw failure.underlying
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard urls.count > 1 else { throw error }
                let payload = (error as? GrannyError)?.payload ?? GrannyErrorPayload(
                    code: "transcription_failed", message: error.localizedDescription
                )
                items.append(TranscriptionResultItem(file: url.path, error: payload))
                partialFailure = true
            }
        }
        return TranscriptionBatchResult(items: items, partialFailure: partialFailure)
    }

    /// Resolves one Voice Memo read-only by identifier or title, then transcribes its local audio with the
    /// same flag, spill, and export behavior as a local file.
    public func transcribeMemo(
        matching queryOrID: String,
        store: any VoiceMemosStore,
        options: TranscriptionOptions = .init()
    ) async throws -> TranscriptionResultItem {
        let record = try await Self.resolveMemo(queryOrID, store: store)
        guard record.isLocal, let audioURL = try await store.localAudioURL(for: record.id),
              Self.hasAudio(at: audioURL) else {
            throw VoiceMemosService.iCloudOnly(id: record.id)
        }
        let targets = try TranscriptExporter.plan(inputs: [audioURL], options: options)?.first
        let library = VoiceMemosService(store: store)
        if let clash = targets?.first(where: { library.isInRecordingsDirectory($0.url.deletingLastPathComponent()) }) {
            throw VoiceMemosService.overwriteRefused(at: clash.url)
        }
        let preparation = EnginePreparation(
            engine: engine, configuration: EngineConfiguration(offline: options.offline, diarize: options.diarize)
        )
        do {
            return try await batchItem(
                url: audioURL, memo: record, options: options, targets: targets, preparation: preparation
            )
        } catch let failure as EnginePreparationFailure {
            throw failure.underlying
        }
    }

    static func resolveMemo(_ queryOrID: String, store: any VoiceMemosStore) async throws -> VoiceMemoRecord {
        let trimmed = queryOrID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GrannyError(code: "usage_error", message: "--memo needs an ID or title.", exitCode: .usageError)
        }
        do {
            return try await store.recording(matchingID: trimmed)
        } catch let error as GrannyError where error.code == "not_found" {
            // Not an identifier: fall through to title search.
        }
        let needle = normalize(trimmed)
        let matches = try await store.listRecordings(filter: VoiceMemoListFilter(query: trimmed))
            .filter { normalize($0.title).contains(needle) }
        let exact = matches.filter { normalize($0.title) == needle }
        let chosen = exact.isEmpty ? matches : exact
        guard chosen.count <= 1 else {
            throw GrannyError(
                code: "ambiguous_target",
                message: "\(chosen.count) Voice Memos match '\(trimmed)'. Pass one candidate's id to --memo.",
                exitCode: .ambiguousTarget,
                candidates: chosen.map {
                    GrannyCandidate(id: $0.id, title: $0.title, date: $0.date, duration: $0.duration, local: $0.isLocal)
                }
            )
        }
        guard let record = chosen.first else {
            throw GrannyError(
                code: "not_found", message: "No Voice Memo matches '\(trimmed)'.", exitCode: .notFound,
                hint: "Run granny memos search to find the recording's id."
            )
        }
        return record
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func hasAudio(at url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        return values?.isRegularFile == true && (values?.fileSize ?? 0) > 0
    }

    private func batchItem(
        url: URL,
        memo: VoiceMemoRecord? = nil,
        options: TranscriptionOptions,
        targets: [ExportTarget]?,
        preparation: EnginePreparation
    ) async throws -> TranscriptionResultItem {
        let configuration = preparation.configuration
        let output = try await MediaAudioDecoder.withStagedPCM(from: url, temporaryRoot: temporaryRoot) { staged in
            try await preparation.prepareIfNeeded()
            try Task.checkCancellation()
            return try await engine.transcribe(
                stagedPCMURL: staged.url,
                duration: staged.duration,
                configuration: configuration
            )
        }
        let item = TranscriptionResultItem(
            file: url.path,
            memoId: memo?.id,
            title: memo?.title,
            text: output.text,
            duration: output.duration,
            characters: output.text.count,
            segments: output.segments,
            words: options.includeWords ? output.words : nil
        )
        if let targets {
            return receipt(for: item, saved: try TranscriptExporter.write(item, to: targets))
        }
        if !options.inline, output.text.count > options.spillThreshold {
            let directory = options.cacheDirectoryURL ?? TranscriptExporter.defaultCacheDirectoryURL()
            let spilled = try TranscriptExporter.spill(item, source: url, directory: directory)
            return receipt(for: item, saved: [spilled.path])
        }
        return item
    }

    private func receipt(for item: TranscriptionResultItem, saved: [String]) -> TranscriptionResultItem {
        TranscriptionResultItem(
            file: item.file,
            memoId: item.memoId,
            title: item.title,
            duration: item.duration,
            characters: item.characters,
            saved: saved
        )
    }
}

/// Loads the engine's models at most once per batch, on the first input that decodes.
private actor EnginePreparation {
    let engine: any TranscriptionEngine
    nonisolated let configuration: EngineConfiguration
    private var prepared = false

    init(engine: any TranscriptionEngine, configuration: EngineConfiguration) {
        self.engine = engine
        self.configuration = configuration
    }

    func prepareIfNeeded() async throws {
        guard !prepared else { return }
        do {
            try await engine.prepare(configuration: configuration)
        } catch {
            throw EnginePreparationFailure(underlying: error)
        }
        prepared = true
    }
}

/// Marks a model-load failure so a batch stops instead of recording it against one file.
private struct EnginePreparationFailure: Error {
    let underlying: any Error
}

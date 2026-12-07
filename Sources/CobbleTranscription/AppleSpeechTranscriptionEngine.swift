import AVFoundation
import Foundation
import SmithCore
import Speech

/// Transcribes staged audio on-device using the system-managed SpeechTranscriber assets.
public actor AppleSpeechTranscriptionEngine: TranscriptionEngine {
    private let requestedLocale: Locale
    private var preparedLocale: Locale?

    public init(locale: Locale = .current) {
        requestedLocale = locale
    }

    public static func validate(configuration: EngineConfiguration) throws {
        guard !configuration.diarize else {
            throw SmithError(
                code: "apple_diarization_unsupported",
                message: "Apple Speech does not provide speaker labels.",
                exitCode: .usageError,
                remediation: "Use --engine fluid with --diarize, or omit --diarize."
            )
        }
    }

    public func prepare(configuration: EngineConfiguration) async throws {
        try Self.validate(configuration: configuration)
        _ = try await prepareLocale(offline: configuration.offline)
    }

    private func prepareLocale(offline: Bool) async throws -> Locale {
        try Task.checkCancellation()
        guard SpeechTranscriber.isAvailable else {
            throw SmithError(
                code: "apple_speech_unavailable",
                message: "Apple Speech transcription is unavailable on this Mac.",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Use --engine fluid."
            )
        }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requestedLocale) else {
            throw Self.unsupportedLocale(requestedLocale)
        }
        let transcriber = Self.transcriber(locale: locale)
        try await Self.prepareAssets(
            status: await AssetInventory.status(forModules: [transcriber]),
            locale: locale,
            offline: offline
        ) {
            try await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall()
            return await AssetInventory.status(forModules: [transcriber]) == .installed
        }
        preparedLocale = locale
        return locale
    }

    public func transcribe(
        stagedPCMURL: URL, duration: Double, configuration: EngineConfiguration
    ) async throws -> RawTranscriptionOutput {
        try Self.validate(configuration: configuration)
        let locale = if let preparedLocale {
            preparedLocale
        } else {
            try await prepareLocale(offline: configuration.offline)
        }
        try Task.checkCancellation()
        let transcriber = Self.transcriber(locale: locale)
        do {
            return try await Self.analyze(stagedPCMURL, transcriber: transcriber, duration: duration)
        } catch {
            try Task.checkCancellation()
            if configuration.offline, let speechError = error as? SFSpeechError, speechError.code == .noModel {
                throw Self.offlineAssetError(locale)
            }
            throw SmithError(
                code: "apple_transcription_failed",
                message: "Apple Speech could not transcribe this audio.",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Retry with --engine fluid."
            )
        }
    }

    private static func transcriber(locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                          attributeOptions: [.audioTimeRange])
    }

    static func prepareAssets(
        status: AssetInventory.Status, locale: Locale, offline: Bool, install: @Sendable () async throws -> Bool
    ) async throws {
        try Task.checkCancellation()
        if status == .installed { return }
        if status == .unsupported { throw unsupportedLocale(locale) }
        if offline { throw offlineAssetError(locale) }
        do {
            if try await install() { return }
        } catch {
            try Task.checkCancellation()
        }
        throw SmithError(
            code: "apple_speech_assets_unavailable",
            message: "Could not install Apple Speech assets for \(locale.identifier).",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Check your connection and retry without --offline, or use --engine fluid."
        )
    }

    private static func unsupportedLocale(_ locale: Locale) -> SmithError {
        SmithError(
            code: "apple_speech_locale_unsupported",
            message: "Apple Speech transcription does not support the system locale \(locale.identifier).",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Use --engine fluid or choose a supported language in macOS Language & Region settings."
        )
    }

    private static func offlineAssetError(_ locale: Locale) -> SmithError {
        SmithError(
            code: "offline_model_unavailable",
            message: "Apple Speech assets for \(locale.identifier) are missing on this Mac and downloads are disabled.",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Run cobble transcribe --engine apple online without --offline to install the assets."
        )
    }

    private static func analyze(
        _ url: URL, transcriber: SpeechTranscriber, duration: Double
    ) async throws -> RawTranscriptionOutput {
        let input = try await AssetInputSequenceProvider.provider(from: AVURLAsset(url: url),
                                                                  compatibleWith: [transcriber])
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        async let output = collect(transcriber, duration: duration)
        do {
            let lastSample = try await analyzer.analyzeSequence(input.analyzerInputs)
            try Task.checkCancellation()
            if let lastSample {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            return try await output
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    private static func collect(
        _ transcriber: SpeechTranscriber, duration: Double
    ) async throws -> RawTranscriptionOutput {
        var text = ""
        var segments: [TranscriptSegment] = []
        var words: [TranscriptWord] = []
        for try await result in transcriber.results where result.isFinal {
            let part = String(result.text.characters)
            appendTranscriptPart(part, to: &text)
            words += timedWords(in: result.text)
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, let timing = timing(result.range) {
                segments.append(TranscriptSegment(start: timing.start, end: timing.end, text: trimmed))
            }
        }
        return RawTranscriptionOutput(text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                      duration: duration, words: words, segments: segments)
    }

    static func appendTranscriptPart(_ part: String, to text: inout String) {
        if let last = text.last, let first = part.first, !last.isWhitespace, !first.isWhitespace {
            text.append(" ")
        }
        text.append(part)
    }

    static func timedWords(in text: AttributedString) -> [TranscriptWord] {
        text.runs.compactMap { run in
            guard let range = run.audioTimeRange, let timing = timing(range) else { return nil }
            let word = String(text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { return nil }
            return TranscriptWord(word: word, start: timing.start, end: timing.end)
        }
    }

    private static func timing(_ range: CMTimeRange) -> (start: Double, end: Double)? {
        let start = range.start.seconds
        let end = range.end.seconds
        guard start.isFinite, end.isFinite, start >= 0, end >= start else { return nil }
        return (start, end)
    }
}

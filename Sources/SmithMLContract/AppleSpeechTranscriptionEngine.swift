import AVFoundation
import Foundation
import os
import SmithCore
import Speech

/// Transcribes audio and video files on-device using the system-managed SpeechTranscriber assets, reading the
/// original file without staging a copy.
public actor AppleSpeechTranscriptionEngine: DirectAssetTranscriptionEngine {
    private let requestedLocale: Locale
    private var preparedLocales: Set<Locale> = []

    public init(locale: Locale = .current) {
        requestedLocale = locale
    }

    public static func validate(configuration: EngineConfiguration) throws {
        try TranscriptionEngineKind.apple.validate(configuration: configuration)
    }

    public func prepare(configuration: EngineConfiguration) async throws {
        try Self.validate(configuration: configuration)
        _ = try await prepareLocale(configuration)
    }

    private func prepareLocale(_ configuration: EngineConfiguration) async throws -> Locale {
        try Task.checkCancellation()
        guard SpeechTranscriber.isAvailable else {
            throw SmithError(
                code: "apple_speech_unavailable",
                message: "Apple Speech transcription is unavailable on this Mac.",
                exitCode: .runtimeOrUncertainFailure,
                remediation: "Use --engine fluid."
            )
        }
        let requested = configuration.language.map(Locale.init(identifier:)) ?? requestedLocale
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
            throw Self.unsupportedLocale(requested)
        }
        if preparedLocales.contains(locale) { return locale }
        let transcriber = Self.transcriber(locale: locale)
        try await Self.prepareAssets(
            status: await AssetInventory.status(forModules: [transcriber]),
            locale: locale,
            offline: configuration.offline
        ) {
            try await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall()
            return await AssetInventory.status(forModules: [transcriber]) == .installed
        }
        preparedLocales.insert(locale)
        return locale
    }

    public func transcribe(
        stagedPCMURL: URL, duration: Double, configuration: EngineConfiguration
    ) async throws -> RawTranscriptionOutput {
        try await transcribe(fileAt: stagedPCMURL, configuration: configuration)
    }

    public func transcribe(
        fileAt url: URL, configuration: EngineConfiguration
    ) async throws -> RawTranscriptionOutput {
        try Self.validate(configuration: configuration)
        let timing = try await MediaAudioDecoder.inspect(url)
        let locale = try await prepareLocale(configuration)
        try Task.checkCancellation()
        let transcriber = Self.transcriber(locale: locale)
        do {
            return try await Self.analyze(url, transcriber: transcriber, timing: timing)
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
            message: "Apple Speech transcription does not support the locale \(locale.identifier).",
            exitCode: .runtimeOrUncertainFailure,
            remediation: "Use --engine fluid, or pass --language with a supported language."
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
        _ url: URL, transcriber: SpeechTranscriber, timing: MediaAudioDecoder.AudioTrackTiming
    ) async throws -> RawTranscriptionOutput {
        let input = try await AssetInputSequenceProvider.provider(from: AVURLAsset(url: url),
                                                                  compatibleWith: [transcriber])
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        async let output = collect(transcriber, duration: timing.duration)
        let firstInputStart = OSAllocatedUnfairLock<Double?>(initialState: nil)
        let inputs = input.analyzerInputs.map { buffer in
            let start = buffer.bufferStartTime?.seconds ?? 0
            firstInputStart.withLock { $0 = $0 ?? start }
            return buffer
        }
        do {
            let lastSample = try await analyzer.analyzeSequence(inputs)
            try Task.checkCancellation()
            if let lastSample {
                try await analyzer.finalizeAndFinish(through: lastSample)
            } else {
                await analyzer.cancelAndFinishNow()
            }
            let transcript = try await output
            return TranscriptionService.applyingStartOffset(
                missingOffset(assetStart: timing.startOffset, firstInputStart: firstInputStart.withLock { $0 }),
                to: transcript
            )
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

    /// How far Apple Speech's times fall short of the file's timeline. Input buffers that already start at the
    /// asset's start offset need no shift.
    static func missingOffset(assetStart: Double, firstInputStart: Double?) -> Double {
        max(0, assetStart - (firstInputStart ?? 0))
    }

    static func appendTranscriptPart(_ part: String, to text: inout String) {
        if let last = text.last, let first = part.first, needsSpace(between: last, and: first) {
            text.append(" ")
        }
        text.append(part)
    }

    /// Chinese and Japanese join without spaces, and no script puts one before closing punctuation or after an
    /// opening bracket.
    private static func needsSpace(between last: Character, and first: Character) -> Bool {
        if last.isWhitespace || first.isWhitespace { return false }
        if ".,!?;:)]}%…".contains(first) || "([{".contains(last) { return false }
        return !isUnspacedScript(last) && !isUnspacedScript(first)
    }

    private static func isUnspacedScript(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first?.value else { return false }
        return switch scalar {
        case 0x3000...0x30FF, // CJK punctuation, Hiragana, Katakana
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF, // Han
             0xFF00...0xFF9F: // fullwidth forms and halfwidth Katakana
            true
        default:
            false
        }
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

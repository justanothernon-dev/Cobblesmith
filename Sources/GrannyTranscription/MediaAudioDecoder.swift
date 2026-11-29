import AVFoundation
import Foundation
import GrannyCore

/// Metadata for a temporary 16 kHz mono PCM file decoded from an Apple media container.
public struct StagedAudio: Sendable, Equatable {
    public let url: URL
    public let duration: Double
    public let sampleRate: Int
    public let channels: Int
    public let startOffset: Double

    public init(
        url: URL,
        duration: Double,
        sampleRate: Int = 16_000,
        channels: Int = 1,
        startOffset: Double = 0
    ) {
        self.url = url
        self.duration = duration
        self.sampleRate = sampleRate
        self.channels = channels
        self.startOffset = startOffset
    }
}

/// Decodes supported Apple audio and video containers into temporary 16 kHz mono PCM via `AVAssetReader`.
public enum MediaAudioDecoder {
    public static let supportedExtensions: Set<String> = ["wav", "m4a", "qta", "caf", "mp4", "mov"]

    private static let activeStaging = ActiveStagingRegistry()

    /// Removes all currently active `granny-pcm-*` staging directories; called on process `SIGINT`/`SIGTERM`.
    public static func cleanupActiveStagingDirectories() {
        activeStaging.removeAll()
    }

    public static func withStagedPCM<T: Sendable>(
        from inputURL: URL,
        temporaryRoot: URL = FileManager.default.temporaryDirectory,
        operation: (StagedAudio) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        guard files.fileExists(atPath: inputURL.path, isDirectory: &isDirectory) else {
            throw GrannyError(
                code: "file_not_found",
                message: "Media file not found at \(inputURL.path).",
                exitCode: .notFound
            )
        }
        guard inputURL.isFileURL, !isDirectory.boolValue, files.isReadableFile(atPath: inputURL.path),
              supportedExtensions.contains(inputURL.pathExtension.lowercased()) else {
            throw unsupportedMedia(inputURL)
        }

        let (reader, output) = try await makeReader(for: inputURL)
        try Task.checkCancellation()
        let directory = temporaryRoot.appendingPathComponent("granny-pcm-\(UUID().uuidString)", isDirectory: true)
        do {
            try files.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw stagingError(error)
        }
        activeStaging.register(directory)
        defer {
            activeStaging.unregister(directory)
            try? files.removeItem(at: directory)
        }

        let wav = directory.appendingPathComponent("audio.wav")
        let timing = try await writePCMOffCooperativePool(from: reader, output: output, inputURL: inputURL, to: wav)
        try Task.checkCancellation()
        let staged = StagedAudio(url: wav, duration: timing.duration, startOffset: timing.startOffset)
        let result = try await operation(staged)
        try Task.checkCancellation()
        return result
    }

    private struct DecodedTiming: Sendable {
        let duration: Double
        let startOffset: Double
    }

    private static let decodeQueue = DispatchQueue(
        label: "dev.grannyswift.media-audio-decoder",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private final class ActiveStagingRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var directories: Set<URL> = []

        func register(_ url: URL) {
            lock.withLock { _ = directories.insert(url) }
        }

        func unregister(_ url: URL) {
            lock.withLock { _ = directories.remove(url) }
        }

        func removeAll() {
            let snapshot = lock.withLock { () -> [URL] in
                let items = Array(directories)
                directories.removeAll()
                return items
            }
            for dir in snapshot {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    private final class ReaderBox: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        private let lock = NSLock()
        private var cancelled = false

        init(reader: AVAssetReader, output: AVAssetReaderTrackOutput) {
            self.reader = reader
            self.output = output
        }

        var isCancelled: Bool {
            lock.withLock { cancelled }
        }

        func checkCancellation() throws {
            if isCancelled { throw CancellationError() }
        }

        func cancel() {
            let shouldCancel = lock.withLock { () -> Bool in
                if cancelled { return false }
                cancelled = true
                return true
            }
            if shouldCancel {
                reader.cancelReading()
            }
        }
    }

    /// Runs blocking `AVAssetReader` decoding off Swift's cooperative thread pool so parallel tasks cannot deadlock.
    private static func writePCMOffCooperativePool(
        from reader: AVAssetReader,
        output: AVAssetReaderTrackOutput,
        inputURL: URL,
        to wav: URL
    ) async throws -> DecodedTiming {
        let box = ReaderBox(reader: reader, output: output)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                decodeQueue.async {
                    do {
                        let timing = try writePCM(box: box, inputURL: inputURL, to: wav)
                        continuation.resume(returning: timing)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    private static var pcmSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
    }

    private static func makeReader(for url: URL) async throws -> (AVAssetReader, AVAssetReaderTrackOutput) {
        let asset = AVURLAsset(url: url)
        do {
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                throw unsupportedMedia(url)
            }
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: pcmSettings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw unsupportedMedia(url) }
            reader.add(output)
            return (reader, output)
        } catch {
            try Task.checkCancellation()
            throw unsupportedMedia(url)
        }
    }

    private static func writePCM(
        box: ReaderBox,
        inputURL: URL,
        to wav: URL
    ) throws -> DecodedTiming {
        let reader = box.reader
        let output = box.output
        try box.checkCancellation()
        guard reader.startReading() else { throw unsupportedMedia(inputURL) }
        defer {
            if reader.status == .reading { reader.cancelReading() }
        }

        let file = try openPCMFile(at: wav)
        defer { file.close() }

        var frames: AVAudioFramePosition = 0
        var firstPTS: Double?
        while let sample = output.copyNextSampleBuffer() {
            try box.checkCancellation()
            guard sample.numSamples > 0 else { continue }
            if firstPTS == nil {
                firstPTS = validPresentationSeconds(of: sample)
            }
            let buffer = try pcmBuffer(from: sample, format: file.processingFormat, inputURL: inputURL)
            try writeBuffer(buffer, to: file)
            frames += AVAudioFramePosition(buffer.frameLength)
        }

        try box.checkCancellation()
        guard reader.status == .completed, frames > 0 else { throw unsupportedMedia(inputURL) }
        return DecodedTiming(
            duration: Double(frames) / file.processingFormat.sampleRate,
            startOffset: firstPTS ?? 0
        )
    }

    private static func validPresentationSeconds(of sample: CMSampleBuffer) -> Double {
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isValid, !pts.isIndefinite, pts.seconds.isFinite, pts.seconds > 0 else { return 0 }
        return pts.seconds
    }

    private static func openPCMFile(at wav: URL) throws -> AVAudioFile {
        do {
            return try AVAudioFile(
                forWriting: wav, settings: pcmSettings, commonFormat: .pcmFormatInt16, interleaved: true
            )
        } catch {
            throw stagingError(error)
        }
    }

    private static func writeBuffer(_ buffer: AVAudioPCMBuffer, to file: AVAudioFile) throws {
        do {
            try file.write(from: buffer)
        } catch {
            throw stagingError(error)
        }
    }

    private static func pcmBuffer(
        from sample: CMSampleBuffer,
        format: AVAudioFormat,
        inputURL: URL
    ) throws -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(sample.numSamples)
        guard let description = sample.formatDescription else { throw unsupportedMedia(inputURL) }
        let sampleFormat = AVAudioFormat(cmAudioFormatDescription: description)
        guard sampleFormat.sampleRate == format.sampleRate,
              sampleFormat.channelCount == format.channelCount,
              sampleFormat.commonFormat == format.commonFormat,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
            throw unsupportedMedia(inputURL)
        }
        buffer.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList
        ) == noErr else {
            throw unsupportedMedia(inputURL)
        }
        return buffer
    }

    private static func unsupportedMedia(_ url: URL) -> GrannyError {
        GrannyError(
            code: "unsupported_media",
            message: "Could not read a supported audio track from \(url.path).",
            exitCode: .usageError,
            hint: "Use a readable WAV, M4A, QTA, CAF, MP4, or MOV file with audio."
        )
    }

    private static func stagingError(_ error: any Error) -> GrannyError {
        GrannyError(
            code: "audio_staging_failed",
            message: "Could not write temporary audio: \(error.localizedDescription)",
            exitCode: .runtimeOrUncertainFailure
        )
    }
}
